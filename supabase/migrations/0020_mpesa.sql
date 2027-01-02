create table public.mpesa_settings(tenant_id uuid primary key references public.tenants, env text not null check(env in('sandbox','production')),
  shortcode text not null check(shortcode ~ '^[0-9]{5,8}$'), till text check(till ~ '^[0-9]{5,8}$'), consumer_key text not null, consumer_secret text not null, passkey text not null);
create table public.mpesa_requests(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, phone text not null check(phone ~ '^254[17][0-9]{8}$'),
  amount integer not null check(amount between 1 and 250000), status text not null default 'pending' check(status in('pending','paid','failed')),
  detail text, receipt text, checkout_id text, token uuid not null default gen_random_uuid(), created_at timestamptz not null default now(),
  unique(tenant_id,receipt), foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
alter table public.mpesa_settings enable row level security; alter table public.mpesa_requests enable row level security;
revoke all on public.mpesa_settings, public.mpesa_requests from anon, authenticated;
grant select(id,tenant_id,branch_id,phone,amount,status,detail,receipt,created_at) on public.mpesa_requests to authenticated;
create policy read on public.mpesa_requests for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier}',branch_id));
create function public.set_mpesa(p_tenant uuid, p_env text, p_shortcode text, p_till text, p_key text, p_secret text, p_passkey text) returns void
language plpgsql security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  if least(length(p_key),length(p_secret),length(p_passkey))<10 then raise exception 'enter all three Daraja keys'; end if;
  insert into public.mpesa_settings values(p_tenant,p_env,p_shortcode,nullif(p_till,''),p_key,p_secret,p_passkey)
    on conflict(tenant_id) do update set env=excluded.env,shortcode=excluded.shortcode,till=excluded.till,consumer_key=excluded.consumer_key,consumer_secret=excluded.consumer_secret,passkey=excluded.passkey;
end $$;
create function public.start_mpesa(p_key uuid, p_branch uuid, p_phone text, p_amount integer) returns boolean language plpgsql security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  if not exists(select 1 from public.mpesa_settings where tenant_id=t) then raise exception 'M-Pesa is not set up yet'; end if;
  perform pg_advisory_xact_lock(hashtext(t::text||p_phone));
  if exists(select 1 from public.mpesa_requests where id=p_key) then return false; end if;
  if exists(select 1 from public.mpesa_requests where tenant_id=t and phone=p_phone and status='pending' and created_at>now()-interval '90 seconds') then raise exception 'a prompt is already waiting on that phone'; end if;
  insert into public.mpesa_requests(id,tenant_id,branch_id,phone,amount) values(p_key,t,p_branch,p_phone,p_amount);
  return true;
end $$;
alter table public.payments add verified boolean not null default false;
create function private.verify_payment() returns trigger language plpgsql security definer set search_path='' as $$
declare a integer;
begin
  new.verified := false;
  if new.method<>'mpesa_manual' then return new; end if;
  select amount into a from public.mpesa_requests where tenant_id=new.tenant_id and receipt=new.reference and status='paid' for update;
  if found then
    if new.amount+(select coalesce(sum(amount),0) from public.payments where tenant_id=new.tenant_id and reference=new.reference)>a then raise exception 'more than was received on that M-Pesa code'; end if;
    new.verified := true;
  end if;
  return new;
end $$;
create trigger verify_payment before insert on public.payments for each row execute function private.verify_payment();
revoke execute on function public.set_mpesa, public.start_mpesa from public, anon;
grant execute on function public.set_mpesa, public.start_mpesa to authenticated;
