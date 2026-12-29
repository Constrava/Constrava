alter table public.memberships add column email text;
create table public.invites(id uuid primary key default gen_random_uuid(), tenant_id uuid not null,
  email text not null, role public.member_role not null check (role<>'owner'), branch_id uuid not null,
  unique(tenant_id,email), foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
create table public.transfers(id uuid primary key, tenant_id uuid not null references public.tenants);
alter table public.invites enable row level security;
alter table public.transfers enable row level security;
revoke all on public.invites, public.transfers from anon, authenticated;
grant select, insert, delete on public.invites to authenticated;
create policy owner_all on public.invites to authenticated
  using (private.can(tenant_id,'{owner}')) with check (private.can(tenant_id,'{owner}'));
grant insert on public.branches to authenticated;
create policy ins on public.branches for insert to authenticated with check (private.can(tenant_id,'{owner}'));

create function public.my_invites() returns table(id uuid, business text, role public.member_role)
language sql stable security definer set search_path='' as $$
  select i.id, t.name, i.role from public.invites i join public.tenants t on t.id=i.tenant_id
  join auth.users u on lower(u.email)=lower(i.email)
  where u.id=auth.uid() and u.email_confirmed_at is not null and t.status='active' $$;
create function public.accept_invite(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare i public.invites;
begin
  perform pg_advisory_xact_lock(hashtext(auth.uid()::text));
  select * into i from public.invites where id=p_id and id in (select m.id from public.my_invites() m) for update;
  if not found then raise exception 'invite not found'; end if;
  if exists(select 1 from public.memberships where user_id=auth.uid()) then raise exception 'already in a business'; end if;
  insert into public.memberships(tenant_id,user_id,role,branch_id,email) values(i.tenant_id,auth.uid(),i.role,i.branch_id,i.email);
  delete from public.invites where id=p_id;
end $$;
create function public.remove_staff(p_tenant uuid, p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'not allowed'; end if;
  delete from public.memberships where tenant_id=p_tenant and user_id=p_user and role<>'owner';
end $$;
create function public.transfer_stock(p_key uuid, p_from uuid, p_to uuid, p_product uuid, p_qty numeric) returns void
language plpgsql security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_from;
  if not private.can(t,'{owner,manager,storekeeper}',p_from) or not private.can(t,'{owner,manager,storekeeper}',p_to)
    or not exists(select 1 from public.branches where id=p_to and tenant_id=t) then raise exception 'not allowed for both branches'; end if;
  if p_from=p_to or p_qty is null or round(p_qty,4)<=0 then raise exception 'invalid transfer'; end if;
  insert into public.transfers values(p_key,t) on conflict do nothing;
  if not found then return; end if;
  update public.stock set on_hand=on_hand-p_qty where branch_id=p_from and product_id=p_product and on_hand>=p_qty;
  if not found then raise exception 'insufficient stock'; end if;
  insert into public.stock values(t,p_to,p_product,p_qty)
    on conflict(branch_id,product_id) do update set on_hand=public.stock.on_hand+excluded.on_hand;
  insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by) values
    (t,p_from,p_product,-p_qty,'transfer_out',p_key,auth.uid()), (t,p_to,p_product,p_qty,'transfer_in',p_key,auth.uid());
end $$;
revoke execute on function public.my_invites, public.accept_invite, public.remove_staff, public.transfer_stock from public, anon;
grant execute on function public.my_invites, public.accept_invite, public.remove_staff, public.transfer_stock to authenticated;
