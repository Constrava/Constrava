alter table public.sale_lines add factor numeric(14,4), add unique(id,sale_id);
update public.sale_lines l set factor=coalesce((select p.factor from public.product_prices p where p.product_id=l.product_id and p.unit=l.unit limit 1),1);
create function private.set_factor() returns trigger language plpgsql security definer set search_path='' as $$
begin select factor into new.factor from public.product_prices where product_id=new.product_id and unit=new.unit limit 1; return new; end $$;
create trigger set_factor before insert on public.sale_lines for each row execute function private.set_factor();
create table public.cash_ups(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, expected numeric(14,2) not null default 0,
  counted numeric(14,2) not null check(counted>=0), created_by uuid not null, created_at timestamptz not null default now());
create table public.returns(id uuid primary key, tenant_id uuid not null, sale_id uuid not null references public.sales, line_id bigint not null,
  qty numeric(14,4) not null check(qty>0), value numeric(14,2) not null, refund numeric(14,2) not null, method text not null check(method in('cash','mpesa_manual')),
  reason text not null check(length(trim(reason))>2), cash_up_id uuid references public.cash_ups, created_by uuid not null, created_at timestamptz not null default now(),
  foreign key(line_id,sale_id) references public.sale_lines(id,sale_id));
alter table public.payments add cash_up_id uuid references public.cash_ups;
create table public.adjustments(id uuid primary key, tenant_id uuid not null);
alter table public.cash_ups enable row level security; alter table public.returns enable row level security; alter table public.adjustments enable row level security;
revoke all on public.cash_ups, public.returns, public.adjustments from anon, authenticated;
grant select on public.cash_ups, public.returns to authenticated;
create policy read on public.cash_ups for select to authenticated using (private.can(tenant_id,'{owner,manager}',branch_id));
create policy read on public.returns for select to authenticated using (exists(select 1 from public.sales s where s.id=sale_id));

create function private.check_payment() returns trigger language plpgsql security definer set search_path='' as $$
begin
  if (select coalesce(sum(amount),0) from public.payments where sale_id=new.sale_id)+new.amount
    > (select total from public.sales where id=new.sale_id)
      - (select coalesce(sum(value-refund),0) from public.returns where sale_id=new.sale_id)
  then raise exception 'amount exceeds balance'; end if;
  return new;
end $$;
create trigger check_payment before insert on public.payments for each row execute function private.check_payment();

create function public.process_return(p_key uuid, p_line bigint, p_qty numeric, p_method text, p_reason text, p_restock boolean)
returns void language plpgsql security definer set search_path='' as $$
declare l public.sale_lines; s public.sales; v numeric; due numeric; back numeric;
begin
  select * into l from public.sale_lines where id=p_line;
  select * into s from public.sales where id=l.sale_id for update;
  if s.id is null or not private.can(s.tenant_id,'{owner,manager}',s.branch_id) then raise exception 'not allowed'; end if;
  if exists(select 1 from public.returns where id=p_key) then return; end if;
  if p_qty is null or round(p_qty,4)<=0 or round(p_qty,4)+(select coalesce(sum(qty),0) from public.returns where line_id=p_line)>l.qty
    then raise exception 'more than was sold'; end if;
  v := round(l.line_total*p_qty/l.qty,2);
  select (select coalesce(sum(amount),0) from public.payments where sale_id=s.id)
    - coalesce(sum(refund),0) - (s.total - coalesce(sum(value),0) - v) into due from public.returns where sale_id=s.id;
  back := least(v, greatest(due,0));
  insert into public.returns(id,tenant_id,sale_id,line_id,qty,value,refund,method,reason,created_by)
    values(p_key,s.tenant_id,s.id,p_line,p_qty,v,back,p_method,p_reason,auth.uid());
  if p_restock then
    update public.stock set on_hand=on_hand+round(p_qty*l.factor,4) where branch_id=s.branch_id and product_id=l.product_id;
    insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by)
      values(s.tenant_id,s.branch_id,l.product_id,round(p_qty*l.factor,4),'return',p_key,auth.uid());
  end if;
end $$;
create function public.adjust_stock(p_key uuid, p_branch uuid, p_product uuid, p_delta numeric, p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager}',p_branch) then raise exception 'not allowed'; end if;
  if p_delta is null or p_delta=0 or length(trim(coalesce(p_reason,'')))<3 then raise exception 'quantity and reason needed'; end if;
  insert into public.adjustments values(p_key,t) on conflict do nothing;
  if not found then return; end if;
  update public.stock set on_hand=on_hand+p_delta where branch_id=p_branch and product_id=p_product and on_hand+p_delta>=0;
  if not found then raise exception 'would make stock negative or no stock record'; end if;
  insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by)
    values(t,p_branch,p_product,p_delta,'adjust: '||p_reason,p_key,auth.uid());
end $$;
create function public.close_cash(p_key uuid, p_branch uuid, p_counted numeric)
returns numeric language plpgsql security definer set search_path='' as $$
declare t uuid; e numeric; r numeric;
begin
  select tenant_id into t from public.branches where id=p_branch for update;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  insert into public.cash_ups(id,tenant_id,branch_id,counted,created_by) values(p_key,t,p_branch,p_counted,auth.uid()) on conflict do nothing;
  if found then
    with x as (update public.payments p set cash_up_id=p_key from public.sales s
      where s.id=p.sale_id and s.branch_id=p_branch and p.method='cash' and p.cash_up_id is null returning p.amount)
      select coalesce(sum(amount),0) into e from x;
    with x as (update public.returns q set cash_up_id=p_key from public.sales s
      where s.id=q.sale_id and s.branch_id=p_branch and q.method='cash' and q.cash_up_id is null returning q.refund)
      select coalesce(sum(refund),0) into r from x;
    update public.cash_ups set expected=e-r where id=p_key;
  end if;
  return (select counted-expected from public.cash_ups where id=p_key and branch_id=p_branch);
end $$;
revoke execute on function public.process_return, public.adjust_stock, public.close_cash from public, anon;
grant execute on function public.process_return, public.adjust_stock, public.close_cash to authenticated;
