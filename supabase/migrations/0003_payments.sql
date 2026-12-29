create table public.payments(id uuid primary key default gen_random_uuid(), tenant_id uuid not null, sale_id uuid not null,
  method text not null check (method in ('cash','mpesa_manual')), amount numeric(14,2) not null check (amount>0),
  reference text, idempotency_key uuid not null, created_by uuid not null, created_at timestamptz not null default now(),
  unique(tenant_id,idempotency_key), unique(tenant_id,reference),
  check ((method='cash' and reference is null) or (method='mpesa_manual' and reference ~ '^[A-Z0-9]{10}$')),
  foreign key(tenant_id,sale_id) references public.sales(tenant_id,id));
alter table public.payments enable row level security;
revoke all on public.payments from anon, authenticated;
grant select on public.payments to authenticated;
create policy read on public.payments for select to authenticated
  using (exists(select 1 from public.sales s where s.id=sale_id));
create function public.record_payment(p_sale uuid, p_key uuid, p_method text, p_amount numeric, p_reference text default null)
returns void language plpgsql security definer set search_path='' as $$
declare s public.sales; paid numeric;
begin
  select * into s from public.sales where id=p_sale for update;
  if not found or not private.can(s.tenant_id,'{owner,manager,cashier}',s.branch_id) then raise exception 'not allowed'; end if;
  if exists(select 1 from public.payments where tenant_id=s.tenant_id and idempotency_key=p_key and sale_id=p_sale) then return; end if;
  select coalesce(sum(amount),0) into paid from public.payments where sale_id=p_sale;
  if p_amount is null or round(p_amount,2)<=0 or paid+round(p_amount,2)>s.total then raise exception 'amount exceeds balance or is invalid'; end if;
  insert into public.payments(tenant_id,sale_id,method,amount,reference,idempotency_key,created_by)
    values(s.tenant_id,p_sale,p_method,p_amount,upper(nullif(trim(p_reference),'')),p_key,auth.uid());
end $$;
revoke execute on function public.record_payment from public, anon;
grant execute on function public.record_payment to authenticated;
