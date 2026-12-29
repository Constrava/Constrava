create table public.mpesa_codes(tenant_id uuid not null, reference text not null, owner uuid not null, primary key(tenant_id,reference));
alter table public.mpesa_codes enable row level security; revoke all on public.mpesa_codes from anon, authenticated;
insert into public.mpesa_codes select tenant_id,reference,id from public.payments where reference is not null;
alter table public.payments drop constraint payments_tenant_id_reference_key, add receipt_id uuid;
create function private.claim_code() returns trigger language plpgsql security definer set search_path='' as $$
declare o uuid := coalesce(new.receipt_id,new.id);
begin
  if new.reference is null then return new; end if;
  insert into public.mpesa_codes values(new.tenant_id,new.reference,o) on conflict do nothing;
  if (select owner from public.mpesa_codes where tenant_id=new.tenant_id and reference=new.reference)<>o then raise exception 'M-Pesa code already used'; end if;
  return new;
end $$;
create trigger claim_code before insert on public.payments for each row execute function private.claim_code();
create function public.pay_customer(p_key uuid, p_branch uuid, p_customer uuid, p_method text, p_amount numeric, p_reference text default null)
returns void language plpgsql security definer set search_path='' as $$
declare t uuid; l record; rest numeric := round(p_amount,2); part numeric;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  perform 1 from public.customers where id=p_customer and tenant_id=t for update;
  if not found then raise exception 'unknown customer'; end if;
  if exists(select 1 from public.payments where receipt_id=p_key) then return; end if;
  if rest is null or rest<=0 then raise exception 'invalid amount'; end if;
  for l in select id,total from public.sales where customer_id=p_customer and branch_id=p_branch order by created_at,id for update loop
    select l.total - (select coalesce(sum(amount),0) from public.payments where sale_id=l.id)
      - (select coalesce(sum(value-refund),0) from public.returns where sale_id=l.id) into part;
    part := least(part,rest);
    if part>0 then
      insert into public.payments(tenant_id,sale_id,method,amount,reference,idempotency_key,created_by,receipt_id)
        values(t,l.id,p_method,part,upper(nullif(trim(p_reference),'')),gen_random_uuid(),auth.uid(),p_key);
      rest := rest-part;
    end if;
    exit when rest=0;
  end loop;
  if rest>0 then raise exception 'more than is owed at this branch'; end if;
end $$;

create table public.expenses(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, amount numeric(14,2) not null check(amount>0),
  category text not null check(length(category) between 2 and 40), note text, from_till boolean not null default true, cash_up_id uuid references public.cash_ups,
  created_by uuid not null default auth.uid(), created_at timestamptz not null default now(), foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
alter table public.expenses enable row level security; revoke all on public.expenses from anon, authenticated;
grant select, insert(id,tenant_id,branch_id,amount,category,note,from_till) on public.expenses to authenticated;
create policy read on public.expenses for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier}',branch_id));
create policy ins on public.expenses for insert to authenticated with check (private.can(tenant_id,'{owner,manager,cashier}',branch_id));

create or replace function public.close_cash(p_key uuid, p_branch uuid, p_counted numeric)
returns numeric language plpgsql security definer set search_path='' as $$
declare t uuid; e numeric; r numeric; x_out numeric;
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
    with x as (update public.expenses set cash_up_id=p_key where branch_id=p_branch and from_till and cash_up_id is null returning amount)
      select coalesce(sum(amount),0) into x_out from x;
    update public.cash_ups set expected=e-r-x_out where id=p_key;
  end if;
  return (select counted-expected from public.cash_ups where id=p_key and branch_id=p_branch);
end $$;

create table public.quotes(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, customer text not null, tier public.price_tier not null,
  lines jsonb not null, total numeric(14,2) not null, created_at timestamptz not null default now(), foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
alter table public.quotes enable row level security; revoke all on public.quotes from anon, authenticated;
grant select on public.quotes to authenticated;
create policy read on public.quotes for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier}',branch_id));
create function public.save_quote(p_key uuid, p_branch uuid, p_customer text, p_lines jsonb, p_tier public.price_tier)
returns void language plpgsql security definer set search_path='' as $$
declare t uuid; l record; pr record; out jsonb := '[]'; tot numeric := 0;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  if p_tier<>'retail' and not private.can(t,'{owner,manager}',p_branch) then raise exception 'tier needs manager'; end if;
  for l in select * from jsonb_to_recordset(p_lines) as x(product_id uuid, unit text, qty numeric) loop
    select r.price, p.name into pr from public.product_prices r join public.products p on p.id=r.product_id
      where r.tenant_id=t and r.product_id=l.product_id and r.unit=l.unit and r.tier=p_tier;
    if not found or l.qty is null or l.qty<=0 then raise exception 'invalid line'; end if;
    tot := tot+round(l.qty*pr.price,2);
    out := out || jsonb_build_object('product_id',l.product_id,'name',pr.name,'unit',l.unit,'qty',l.qty,'price',pr.price);
  end loop;
  if tot=0 and out='[]' then raise exception 'empty quotation'; end if;
  insert into public.quotes(id,tenant_id,branch_id,customer,tier,lines,total) values(p_key,t,p_branch,coalesce(nullif(trim(p_customer),''),'Customer'),p_tier,out,tot) on conflict do nothing;
end $$;

alter table public.products add reorder_level numeric(14,4) check(reorder_level>=0);
create function public.daily_report(p_branch uuid, p_day date) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t uuid; a timestamptz := p_day::timestamp at time zone 'Africa/Nairobi'; z timestamptz := (p_day+1)::timestamp at time zone 'Africa/Nairobi';
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager}',p_branch) then raise exception 'not allowed'; end if;
  return jsonb_build_object(
    'sales_count',(select count(*) from public.sales where branch_id=p_branch and created_at>=a and created_at<z),
    'sales',(select coalesce(sum(total),0) from public.sales where branch_id=p_branch and created_at>=a and created_at<z),
    'vat',(select coalesce(sum(l.vat_amount),0) from public.sale_lines l join public.sales s on s.id=l.sale_id where s.branch_id=p_branch and s.created_at>=a and s.created_at<z),
    'returns',(select coalesce(sum(r.value),0) from public.returns r join public.sales s on s.id=r.sale_id where s.branch_id=p_branch and r.created_at>=a and r.created_at<z),
    'cash',(select coalesce(sum(p.amount),0) from public.payments p join public.sales s on s.id=p.sale_id where s.branch_id=p_branch and p.method='cash' and p.created_at>=a and p.created_at<z),
    'mpesa',(select coalesce(sum(p.amount),0) from public.payments p join public.sales s on s.id=p.sale_id where s.branch_id=p_branch and p.method='mpesa_manual' and p.created_at>=a and p.created_at<z),
    'expenses',(select coalesce(sum(amount),0) from public.expenses where branch_id=p_branch and created_at>=a and created_at<z),
    'low',(select coalesce(jsonb_agg(jsonb_build_object('name',p.name,'on_hand',coalesce(k.on_hand,0),'level',p.reorder_level) order by p.name),'[]')
      from public.products p left join public.stock k on k.product_id=p.id and k.branch_id=p_branch
      where p.tenant_id=t and coalesce(k.on_hand,0)<=p.reorder_level));
end $$;
revoke execute on function public.pay_customer, public.save_quote, public.daily_report from public, anon;
grant execute on function public.pay_customer, public.save_quote, public.daily_report to authenticated;
