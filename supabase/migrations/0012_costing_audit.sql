create table public.product_costs(product_id uuid primary key, tenant_id uuid not null, cost numeric(14,4) not null check(cost>=0),
  foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create table public.line_costs(line_id bigint primary key references public.sale_lines, cost numeric(14,2) not null);
alter table public.product_costs enable row level security; alter table public.line_costs enable row level security;
revoke all on public.product_costs, public.line_costs from anon, authenticated;
grant select, insert, update on public.product_costs to authenticated;
create policy boss on public.product_costs to authenticated using (private.can(tenant_id,'{owner,manager}')) with check (private.can(tenant_id,'{owner,manager}'));
create function private.average_cost() returns trigger language plpgsql security definer set search_path='' as $$
declare q numeric := new.received-old.received; have numeric;
begin
  if exists(select 1 from public.purchase_orders where id=new.po_id and cancelled_at is not null) then raise exception 'order was cancelled'; end if;
  if q<=0 then return new; end if;
  select coalesce(sum(on_hand),0) into have from public.stock where product_id=new.product_id;
  insert into public.product_costs values(new.product_id,new.tenant_id,new.unit_cost)
    on conflict(product_id) do update set cost=round((have*public.product_costs.cost+q*new.unit_cost)/(have+q),4);
  return new;
end $$;
alter table public.purchase_orders add cancelled_at timestamptz;
create trigger average_cost before update of received on public.po_lines for each row execute function private.average_cost();
create function private.cost_line() returns trigger language plpgsql security definer set search_path='' as $$
begin
  insert into public.line_costs select new.id, round(new.qty*new.factor*cost,2) from public.product_costs where product_id=new.product_id;
  return new;
end $$;
create trigger cost_line after insert on public.sale_lines for each row execute function private.cost_line();
create function public.profit_report(p_branch uuid, p_day date) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager}',p_branch) then raise exception 'not allowed'; end if;
  return (select jsonb_build_object('cost',coalesce(sum(c.cost),0),'profit',coalesce(sum(l.line_total-l.vat_amount-c.cost),0),'uncosted',count(*) filter(where c.cost is null))
    from public.sale_lines l join public.sales s on s.id=l.sale_id left join public.line_costs c on c.line_id=l.id
    where s.branch_id=p_branch and (s.created_at at time zone 'Africa/Nairobi')::date=p_day);
end $$;

create table public.supplier_returns(id uuid primary key, tenant_id uuid not null, line_id bigint not null references public.po_lines,
  qty numeric(14,4) not null check(qty>0), reason text not null check(length(trim(reason))>2), created_at timestamptz not null default now());
alter table public.supplier_returns enable row level security; revoke all on public.supplier_returns from anon, authenticated;
grant select on public.supplier_returns to authenticated;
create policy read on public.supplier_returns for select to authenticated using (private.can(tenant_id,'{owner,manager}'));
create or replace view public.supplier_balances with (security_invoker=true) as
  select s.id, s.tenant_id, s.name,
    coalesce((select sum(round(l.received*l.unit_cost,2)) from public.po_lines l join public.purchase_orders o on o.id=l.po_id where o.supplier_id=s.id),0)
    - coalesce((select sum(amount) from public.supplier_payments p where p.supplier_id=s.id),0)
    - coalesce((select sum(round(r.qty*l.unit_cost,2)) from public.supplier_returns r join public.po_lines l on l.id=r.line_id join public.purchase_orders o on o.id=l.po_id where o.supplier_id=s.id),0) as balance
  from public.suppliers s where private.can(s.tenant_id,'{owner}');
create function public.return_to_supplier(p_key uuid, p_line bigint, p_qty numeric, p_reason text) returns void language plpgsql security definer set search_path='' as $$
declare l public.po_lines; b uuid;
begin
  select * into l from public.po_lines where id=p_line for update;
  select branch_id into b from public.purchase_orders where id=l.po_id;
  if b is null or not private.can(l.tenant_id,'{owner,manager}',b) then raise exception 'not allowed'; end if;
  if exists(select 1 from public.supplier_returns where id=p_key) then return; end if;
  if p_qty is null or round(p_qty,4)<=0 or round(p_qty,4)+(select coalesce(sum(qty),0) from public.supplier_returns where line_id=p_line)>l.received then raise exception 'more than was received'; end if;
  insert into public.supplier_returns values(p_key,l.tenant_id,p_line,p_qty,p_reason);
  update public.stock set on_hand=on_hand-p_qty where branch_id=b and product_id=l.product_id and on_hand>=p_qty;
  if not found then raise exception 'not enough stock to send back'; end if;
  insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by) values(l.tenant_id,b,l.product_id,-p_qty,'supplier_return',p_key,auth.uid());
end $$;
create function public.cancel_order(p_order uuid) returns void language plpgsql security definer set search_path='' as $$
declare o public.purchase_orders;
begin
  select * into o from public.purchase_orders where id=p_order for update;
  if not found or not private.can(o.tenant_id,'{owner,manager}',o.branch_id) then raise exception 'not allowed'; end if;
  update public.purchase_orders set cancelled_at=coalesce(cancelled_at,now()) where id=p_order;
end $$;

create table public.audit_log(id bigint generated always as identity primary key, tenant_id uuid not null, actor uuid, area text not null,
  action text not null, before jsonb, after jsonb, at timestamptz not null default now());
alter table public.audit_log enable row level security; revoke all on public.audit_log from anon, authenticated;
grant select on public.audit_log to authenticated;
create policy owner_read on public.audit_log for select to authenticated using (private.can(tenant_id,'{owner}'));
create function private.audit() returns trigger language plpgsql security definer set search_path='' as $$
declare o jsonb := case when tg_op<>'INSERT' then to_jsonb(old) end; n jsonb := case when tg_op<>'DELETE' then to_jsonb(new) end;
begin
  insert into public.audit_log(tenant_id,actor,area,action,before,after) values((coalesce(n,o)->>'tenant_id')::uuid,auth.uid(),tg_table_name,lower(tg_op),o,n);
  return null;
end $$;
do $$ declare t text; begin
  foreach t in array array['products','product_prices','product_costs','customers','business_settings','memberships','invites','storefronts','suppliers','purchase_orders','supplier_payments','supplier_returns','returns','expenses','cash_ups'] loop
    execute format('create trigger audit after insert or update or delete on public.%I for each row execute function private.audit()', t);
  end loop;
end $$;
revoke execute on function public.profit_report, public.return_to_supplier, public.cancel_order from public, anon;
grant execute on function public.profit_report, public.return_to_supplier, public.cancel_order to authenticated;
