create table public.suppliers(id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants,
  name text not null, phone text, unique(tenant_id,id), unique(tenant_id,name));
create table public.purchase_orders(id uuid primary key, tenant_id uuid not null, branch_id uuid not null,
  supplier_id uuid not null, created_at timestamptz not null default now(), unique(tenant_id,id),
  foreign key(tenant_id,branch_id) references public.branches(tenant_id,id),
  foreign key(tenant_id,supplier_id) references public.suppliers(tenant_id,id));
create table public.po_lines(id bigint generated always as identity primary key, tenant_id uuid not null, po_id uuid not null,
  product_id uuid not null, qty numeric(14,4) not null check(qty>0), unit_cost numeric(14,2) not null check(unit_cost>=0),
  received numeric(14,4) not null default 0 check(received>=0 and received<=qty),
  foreign key(tenant_id,po_id) references public.purchase_orders(tenant_id,id),
  foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create table public.goods_receipts(id uuid primary key, tenant_id uuid not null, po_id uuid not null,
  created_by uuid not null, created_at timestamptz not null default now(),
  foreign key(tenant_id,po_id) references public.purchase_orders(tenant_id,id));
create table public.supplier_payments(id uuid primary key, tenant_id uuid not null, supplier_id uuid not null,
  amount numeric(14,2) not null check(amount>0), created_at timestamptz not null default now(),
  foreign key(tenant_id,supplier_id) references public.suppliers(tenant_id,id));
do $$ declare t text; begin
  foreach t in array array['suppliers','purchase_orders','po_lines','goods_receipts','supplier_payments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;
grant insert on public.suppliers to authenticated;
create policy read on public.suppliers for select to authenticated using (private.can(tenant_id,'{owner,manager,storekeeper}'));
create policy ins on public.suppliers for insert to authenticated with check (private.can(tenant_id,'{owner,manager}'));
create policy read on public.purchase_orders for select to authenticated using (private.can(tenant_id,'{owner,manager,storekeeper}',branch_id));
create policy read on public.po_lines for select to authenticated using (exists(select 1 from public.purchase_orders o where o.id=po_id));
create policy read on public.goods_receipts for select to authenticated using (exists(select 1 from public.purchase_orders o where o.id=po_id));
create policy read on public.supplier_payments for select to authenticated using (private.can(tenant_id,'{owner}'));

create view public.supplier_balances with (security_invoker=true) as
  select s.id, s.tenant_id, s.name,
    coalesce((select sum(round(l.received*l.unit_cost,2)) from public.po_lines l join public.purchase_orders o on o.id=l.po_id where o.supplier_id=s.id),0)
    - coalesce((select sum(amount) from public.supplier_payments p where p.supplier_id=s.id),0) as balance
  from public.suppliers s where private.can(s.tenant_id,'{owner}');
revoke all on public.supplier_balances from anon, authenticated;
grant select on public.supplier_balances to authenticated;

create function public.create_order(p_key uuid, p_branch uuid, p_supplier uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager}',p_branch) then raise exception 'not allowed'; end if;
  if coalesce(jsonb_array_length(p_lines),0)=0 then raise exception 'empty order'; end if;
  insert into public.purchase_orders(id,tenant_id,branch_id,supplier_id) values(p_key,t,p_branch,p_supplier) on conflict(id) do nothing;
  if not found then return; end if;
  insert into public.po_lines(tenant_id,po_id,product_id,qty,unit_cost)
    select t,p_key,x.product_id,x.qty,x.unit_cost from jsonb_to_recordset(p_lines) as x(product_id uuid, qty numeric, unit_cost numeric);
end $$;
create function public.receive_goods(p_key uuid, p_order uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare o public.purchase_orders; l record; prod uuid; n int:=0;
begin
  select * into o from public.purchase_orders where id=p_order for update;
  if not found or not private.can(o.tenant_id,'{owner,manager,storekeeper}',o.branch_id) then raise exception 'not allowed'; end if;
  insert into public.goods_receipts values(p_key,o.tenant_id,o.id,auth.uid()) on conflict(id) do nothing;
  if not found then return; end if;
  for l in select * from jsonb_to_recordset(p_lines) as x(line_id bigint, qty numeric) order by line_id loop
    if l.qty is null or round(l.qty,4)<=0 then raise exception 'invalid quantity'; end if;
    update public.po_lines set received=received+l.qty where id=l.line_id and po_id=o.id and received+l.qty<=qty returning product_id into prod;
    if not found then raise exception 'more than was ordered'; end if;
    insert into public.stock values(o.tenant_id,o.branch_id,prod,l.qty)
      on conflict(branch_id,product_id) do update set on_hand=public.stock.on_hand+excluded.on_hand;
    insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by)
      values(o.tenant_id,o.branch_id,prod,l.qty,'goods_received',p_key,auth.uid());
    n:=n+1;
  end loop;
  if n=0 then raise exception 'nothing to receive'; end if;
end $$;
create function public.pay_supplier(p_key uuid, p_supplier uuid, p_amount numeric) returns void
language plpgsql security definer set search_path='' as $$
declare s public.suppliers; owed numeric;
begin
  select * into s from public.suppliers where id=p_supplier for update;
  if not found or not private.can(s.tenant_id,'{owner}') then raise exception 'not allowed'; end if;
  if exists(select 1 from public.supplier_payments where id=p_key) then return; end if;
  select balance into owed from public.supplier_balances where id=p_supplier;
  if p_amount is null or round(p_amount,2)<=0 or round(p_amount,2)>owed then raise exception 'amount exceeds what is owed or is invalid'; end if;
  insert into public.supplier_payments(id,tenant_id,supplier_id,amount) values(p_key,s.tenant_id,p_supplier,p_amount);
end $$;
revoke execute on function public.create_order, public.receive_goods, public.pay_supplier from public, anon;
grant execute on function public.create_order, public.receive_goods, public.pay_supplier to authenticated;
