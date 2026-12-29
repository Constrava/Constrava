create table public.customers(id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants,
  name text not null check(length(name) between 2 and 80), phone text not null, credit_limit numeric(14,2) not null default 0 check(credit_limit>=0),
  unique(tenant_id,id), unique(tenant_id,phone));
alter table public.customers enable row level security;
revoke all on public.customers from anon, authenticated;
grant select, insert, update on public.customers to authenticated;
create policy read on public.customers for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier}'));
create policy ins on public.customers for insert to authenticated with check (private.can(tenant_id,'{owner,manager}') or (private.can(tenant_id,'{cashier}') and credit_limit=0));
create policy upd on public.customers for update to authenticated using (private.can(tenant_id,'{owner,manager}')) with check (private.can(tenant_id,'{owner,manager}'));
alter table public.sales add customer_id uuid, add foreign key(tenant_id,customer_id) references public.customers(tenant_id,id);
create view public.customer_balances with (security_invoker=true) as
  select c.id, c.tenant_id, c.name, c.phone, c.credit_limit,
    coalesce((select sum(s.total
      - coalesce((select sum(amount) from public.payments p where p.sale_id=s.id),0)
      - coalesce((select sum(value-refund) from public.returns r where r.sale_id=s.id),0)) from public.sales s where s.customer_id=c.id),0) as balance
  from public.customers c;
revoke all on public.customer_balances from anon, authenticated;
grant select on public.customer_balances to authenticated;
drop function public.checkout;
create function public.checkout(p_key uuid, p_branch uuid, p_lines jsonb, p_tier public.price_tier, p_method text default null, p_amount numeric default null,
  p_reference text default null, p_customer uuid default null) returns uuid language plpgsql security definer set search_path='' as $$
declare t uuid; s uuid; c public.customers; due numeric;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  if p_customer is not null then
    select * into c from public.customers where id=p_customer and tenant_id=t for update;
    if not found then raise exception 'unknown customer'; end if;
  end if;
  select id into s from public.sales where tenant_id=t and idempotency_key=p_key and branch_id=p_branch;
  if found then return s; end if;
  s := public.post_sale(p_branch,p_key,p_lines,p_tier);
  update public.sales set customer_id=p_customer where id=s;
  if p_method is not null then
    perform public.record_payment(s,p_key,p_method,least(p_amount,(select total from public.sales where id=s)),p_reference);
  end if;
  select total - coalesce((select sum(amount) from public.payments where sale_id=s),0) into due from public.sales where id=s;
  if due>0 then
    if p_customer is null then raise exception 'choose a customer to leave a balance'; end if;
    if (select balance from public.customer_balances where id=p_customer)>c.credit_limit then raise exception 'over the credit limit'; end if;
  end if;
  return s;
end $$;
revoke execute on function public.checkout from public, anon;
grant execute on function public.checkout to authenticated;
revoke execute on function public.post_sale from authenticated;
