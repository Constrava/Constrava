alter policy read on public.stock using (private.can(tenant_id,'{owner,manager,cashier,storekeeper}',branch_id));
alter policy read on public.sales using (private.can(tenant_id,'{owner,manager,cashier,storekeeper}',branch_id));
alter policy read on public.stock_movements using (private.can(tenant_id,'{owner,manager,cashier,storekeeper}',branch_id));
create table public.deliveries(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, sale_id uuid not null unique references public.sales,
  address text not null check(length(address) between 3 and 200), phone text not null, due date not null, driver_id uuid, items jsonb not null,
  status text not null default 'scheduled' check(status in('scheduled','dispatched','delivered','failed')), recipient text, note text,
  dispatched_at timestamptz, closed_at timestamptz, foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
alter table public.deliveries enable row level security; revoke all on public.deliveries from anon, authenticated;
grant select on public.deliveries to authenticated;
create policy read on public.deliveries for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier,storekeeper}',branch_id)
  or (driver_id=auth.uid() and private.can(tenant_id,'{driver}',branch_id)));
create trigger audit after insert or update on public.deliveries for each row execute function private.audit();
create function public.drivers(p_branch uuid) returns table(id uuid, email text) language sql stable security definer set search_path='' as $$
  select m.user_id, m.email from public.memberships m join public.branches b on b.tenant_id=m.tenant_id
  where b.id=p_branch and m.role='driver' and (m.branch_id is null or m.branch_id=b.id) and private.can(b.tenant_id,'{owner,manager,cashier,storekeeper}',b.id) $$;
create function public.schedule_delivery(p_key uuid, p_sale uuid, p_address text, p_phone text, p_due date, p_driver uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare s public.sales; it jsonb;
begin
  select * into s from public.sales where id=p_sale for update;
  if not found or not private.can(s.tenant_id,'{owner,manager,cashier}',s.branch_id) then raise exception 'not allowed'; end if;
  if p_driver is not null and not exists(select 1 from public.drivers(s.branch_id) d where d.id=p_driver) then raise exception 'not a driver at this branch'; end if;
  select jsonb_agg(jsonb_build_object('name',p.name,'qty',l.qty,'unit',l.unit) order by l.id) into it
    from public.sale_lines l join public.products p on p.id=l.product_id where l.sale_id=p_sale;
  insert into public.deliveries(id,tenant_id,branch_id,sale_id,address,phone,due,driver_id,items)
    values(p_key,s.tenant_id,s.branch_id,p_sale,p_address,p_phone,p_due,p_driver,it)
    on conflict(sale_id) do update set address=excluded.address, phone=excluded.phone, due=excluded.due, driver_id=excluded.driver_id,
      status='scheduled', recipient=null, note=null, dispatched_at=null, closed_at=null
    where public.deliveries.status in('scheduled','failed');
  if not found then raise exception 'this delivery is already on the way or done'; end if;
end $$;
create function public.update_delivery(p_id uuid, p_status text, p_recipient text default null, p_note text default null)
returns void language plpgsql security definer set search_path='' as $$
declare d public.deliveries;
begin
  select * into d from public.deliveries where id=p_id for update;
  if not found or not (private.can(d.tenant_id,'{owner,manager,cashier,storekeeper}',d.branch_id)
    or (coalesce(d.driver_id=auth.uid(),false) and private.can(d.tenant_id,'{driver}',d.branch_id))) then raise exception 'not allowed'; end if;
  if d.status=p_status then return; end if;
  if not ((d.status='scheduled' and p_status='dispatched') or (d.status='dispatched' and p_status in('delivered','failed'))) then raise exception 'not possible from %', d.status; end if;
  if p_status='delivered' and length(trim(coalesce(p_recipient,'')))<2 then raise exception 'enter who received the goods'; end if;
  if p_status='failed' and length(trim(coalesce(p_note,'')))<3 then raise exception 'say why it failed'; end if;
  update public.deliveries set status=p_status, recipient=p_recipient, note=p_note,
    dispatched_at=coalesce(dispatched_at,now()), closed_at=case when p_status<>'dispatched' then now() end where id=p_id;
end $$;
revoke execute on function public.drivers, public.schedule_delivery, public.update_delivery from public, anon;
grant execute on function public.drivers, public.schedule_delivery, public.update_delivery to authenticated;
