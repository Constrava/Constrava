alter table public.payments drop constraint payments_method_check, drop constraint payments_check,
  add constraint payments_method_check check(method in('cash','mpesa_manual','write_off')),
  add constraint payments_check check((method<>'mpesa_manual' and reference is null) or (method='mpesa_manual' and reference ~ '^[A-Z0-9]{10}$'));
do $$ declare d text := pg_get_functiondef('private.ledger(uuid)'::regprocedure); n text; begin
  n := replace(d,$a$when 'cash' then '1000' else '1010' end,p.amount$a$,$b$when 'cash' then '1000' when 'write_off' then '6100' else '1010' end,p.amount$b$);
  if n=d then raise exception 'ledger not patched'; end if; execute n; end $$;
create function private.no_return_after_write_off() returns trigger language plpgsql security definer set search_path='' as $$
begin if exists(select 1 from public.payments where sale_id=new.sale_id and method='write_off') then raise exception 'this debt was written off: ask your accountant'; end if; return new; end $$;
create trigger no_return_after_write_off before insert on public.returns for each row execute function private.no_return_after_write_off();
create function public.write_off(p_key uuid, p_sale uuid, p_amount numeric) returns void language plpgsql security definer set search_path='' as $$
declare s public.sales;
begin
  select * into s from public.sales where id=p_sale for update;
  if not found or not private.can(s.tenant_id,'{owner}') then raise exception 'owner only'; end if;
  perform public.record_payment(p_sale,p_key,'write_off',p_amount);
end $$;

drop function public.pay_supplier;
create function public.pay_supplier(p_key uuid, p_supplier uuid, p_amount numeric, p_from text default '1020') returns void
language plpgsql security definer set search_path='' as $$
declare s public.suppliers; owed numeric;
begin
  select * into s from public.suppliers where id=p_supplier for update;
  if not found or not private.can(s.tenant_id,'{owner}') then raise exception 'not allowed'; end if;
  if exists(select 1 from public.supplier_payments where id=p_key) then return; end if;
  if p_from not in('1000','1010','1020') then raise exception 'pay from cash, M-Pesa or bank'; end if;
  select balance into owed from public.supplier_balances where id=p_supplier;
  if p_amount is null or round(p_amount,2)<=0 or round(p_amount,2)>owed then raise exception 'amount exceeds what is owed or is invalid'; end if;
  insert into public.supplier_payments(id,tenant_id,supplier_id,amount,paid_from) values(p_key,s.tenant_id,p_supplier,p_amount,p_from);
end $$;
create table public.supplier_invoices(id uuid primary key default gen_random_uuid(), tenant_id uuid not null, supplier_id uuid not null,
  number text not null, day date not null, due date not null, amount numeric(14,2) not null check(amount>0),
  unique(tenant_id,supplier_id,number), foreign key(tenant_id,supplier_id) references public.suppliers(tenant_id,id));
alter table public.supplier_invoices enable row level security; revoke all on public.supplier_invoices from anon, authenticated;
grant select, insert on public.supplier_invoices to authenticated;
create policy boss on public.supplier_invoices to authenticated using (private.can(tenant_id,'{owner,manager}')) with check (private.can(tenant_id,'{owner,manager}'));
create trigger audit after insert on public.supplier_invoices for each row execute function private.audit();

create function private.supplier_entries(s uuid) returns table(day date, what text, amount numeric) language sql stable security definer set search_path='' as $$
  select (m.created_at at time zone 'Africa/Nairobi')::date, 'Goods received', round(m.qty*(select avg(l.unit_cost) from public.po_lines l where l.po_id=o.id and l.product_id=m.product_id),2)
    from public.stock_movements m join public.goods_receipts g on g.id=m.ref join public.purchase_orders o on o.id=g.po_id where m.reason='goods_received' and o.supplier_id=s
  union all select (p.created_at at time zone 'Africa/Nairobi')::date,'Payment',-p.amount from public.supplier_payments p where p.supplier_id=s
  union all select (r.created_at at time zone 'Africa/Nairobi')::date,'Returned: '||r.reason,-round(r.qty*l.unit_cost,2) from public.supplier_returns r join public.po_lines l on l.id=r.line_id join public.purchase_orders o on o.id=l.po_id where o.supplier_id=s $$;
revoke execute on function private.supplier_entries from public;
create function public.supplier_statement(p_supplier uuid) returns table(day date, what text, amount numeric) language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can((select tenant_id from public.suppliers where id=p_supplier),'{owner}') then raise exception 'owner only'; end if;
  return query select * from private.supplier_entries(p_supplier) e order by e.day, e.amount desc;
end $$;
-- payments and returns settle the oldest goods first
create function public.payables_ageing(p_tenant uuid) returns table(supplier text, d30 numeric, d60 numeric, d90 numeric, older numeric)
language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  return query with e as (select s.id, s.name, x.day, x.amount from public.suppliers s, private.supplier_entries(s.id) x where s.tenant_id=p_tenant),
    paid as (select id, -coalesce(sum(amount) filter(where amount<0),0) p from e group by id),
    r as (select id, name, day, amount, sum(amount) over(partition by id order by day, amount rows unbounded preceding) run from e where amount>0),
    o as (select r.name, current_date-r.day age, greatest(0,least(r.amount,r.run-paid.p)) due from r join paid using(id))
  select o.name, coalesce(sum(due) filter(where age<=30),0), coalesce(sum(due) filter(where age between 31 and 60),0), coalesce(sum(due) filter(where age between 61 and 90),0), coalesce(sum(due) filter(where age>90),0)
    from o where due>0 group by o.name order by o.name;
end $$;

create table public.reconciliations(id uuid primary key, tenant_id uuid not null, account text not null, day date not null,
  statement numeric(14,2) not null, books numeric(14,2) not null, created_by uuid not null default auth.uid(), created_at timestamptz not null default now());
alter table public.reconciliations enable row level security; revoke all on public.reconciliations from anon, authenticated;
grant select on public.reconciliations to authenticated;
create policy read on public.reconciliations for select to authenticated using (private.can(tenant_id,'{owner}'));
create function public.reconcile(p_key uuid, p_tenant uuid, p_account text, p_day date, p_statement numeric) returns numeric
language plpgsql security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  if p_account not in('1000','1010','1020') then raise exception 'choose cash, M-Pesa or bank'; end if;
  insert into public.reconciliations(id,tenant_id,account,day,statement,books) values(p_key,p_tenant,p_account,p_day,p_statement,
    (select coalesce(sum(amt),0) from private.ledger(p_tenant) where acc=p_account and day<=p_day)) on conflict do nothing;
  return (select statement-books from public.reconciliations where id=p_key and tenant_id=p_tenant);
end $$;
revoke execute on function public.write_off, public.pay_supplier, public.supplier_statement, public.payables_ageing, public.reconcile from public, anon;
grant execute on function public.write_off, public.pay_supplier, public.supplier_statement, public.payables_ageing, public.reconcile to authenticated;
