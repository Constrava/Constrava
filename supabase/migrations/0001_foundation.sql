create schema if not exists private;
create type public.member_role as enum ('owner','manager','cashier','storekeeper');
create type public.price_tier as enum ('retail','wholesale','bulk','contractor');
create table public.tenants(id uuid primary key default gen_random_uuid(), name text not null,
  slug text not null unique check (slug ~ '^[a-z0-9-]{3,40}$'),
  status text not null default 'active' check (status in ('active','suspended')));
create table public.branches(id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants, name text not null, unique(tenant_id,id), unique(tenant_id,name));
create table public.memberships(tenant_id uuid not null references public.tenants,
  user_id uuid not null references auth.users, role public.member_role not null,
  branch_id uuid, primary key(tenant_id,user_id),
  foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
create table public.products(id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants, sku text not null, name text not null,
  base_unit text not null, unique(tenant_id,id), unique(tenant_id,sku));
create table public.product_prices(tenant_id uuid not null, product_id uuid not null,
  unit text not null, factor numeric(14,4) not null check (factor>0),
  tier public.price_tier not null default 'retail', price numeric(14,2) not null check (price>=0),
  primary key(product_id,unit,tier), foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create table public.stock(tenant_id uuid not null, branch_id uuid not null, product_id uuid not null,
  on_hand numeric(16,4) not null default 0 check (on_hand>=0), primary key(branch_id,product_id),
  foreign key(tenant_id,branch_id) references public.branches(tenant_id,id),
  foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create table public.sales(id uuid primary key default gen_random_uuid(), tenant_id uuid not null,
  branch_id uuid not null, idempotency_key uuid not null, total numeric(14,2) not null default 0,
  created_by uuid not null, created_at timestamptz not null default now(),
  unique(tenant_id,id), unique(tenant_id,idempotency_key),
  foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
create table public.sale_lines(id bigint generated always as identity primary key, tenant_id uuid not null,
  sale_id uuid not null, product_id uuid not null, unit text not null, qty numeric(14,4) not null check(qty>0),
  unit_price numeric(14,2) not null, line_total numeric(14,2) not null,
  foreign key(tenant_id,sale_id) references public.sales(tenant_id,id),
  foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create table public.stock_movements(id bigint generated always as identity primary key, tenant_id uuid not null,
  branch_id uuid not null, product_id uuid not null, qty numeric(16,4) not null,
  reason text not null, ref uuid, created_by uuid not null, created_at timestamptz not null default now(),
  foreign key(tenant_id,branch_id) references public.branches(tenant_id,id),
  foreign key(tenant_id,product_id) references public.products(tenant_id,id));
create function private.can(t uuid, roles public.member_role[] default null, b uuid default null)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.memberships m join public.tenants x on x.id=m.tenant_id
    where m.tenant_id=t and m.user_id=auth.uid() and x.status='active'
      and (roles is null or m.role=any(roles))
      and (b is null or m.branch_id is null or m.branch_id=b)) $$;
grant usage on schema private to authenticated;
do $$ declare t text; begin
  foreach t in array array['tenants','branches','memberships','products','product_prices','stock','sales','sale_lines','stock_movements'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
  foreach t in array array['branches','products','product_prices'] loop
    execute format('create policy read on public.%I for select to authenticated using (private.can(tenant_id))', t);
  end loop;
  foreach t in array array['products','product_prices'] loop
    execute format('grant insert, update on public.%I to authenticated', t);
    execute format($p$create policy ins on public.%I for insert to authenticated with check (private.can(tenant_id,'{owner,manager}'))$p$, t);
    execute format($p$create policy upd on public.%I for update to authenticated using (private.can(tenant_id,'{owner,manager}')) with check (private.can(tenant_id,'{owner,manager}'))$p$, t);
  end loop;
  foreach t in array array['stock','sales','stock_movements'] loop
    execute format('create policy read on public.%I for select to authenticated using (private.can(tenant_id,null,branch_id))', t);
  end loop;
end $$;
create policy read on public.tenants for select to authenticated using (private.can(id));
create policy read on public.memberships for select to authenticated
  using (private.can(tenant_id,'{owner}') or user_id=auth.uid());
create policy read on public.sale_lines for select to authenticated
  using (exists(select 1 from public.sales s where s.id=sale_id));
create function public.receive_stock(p_branch uuid, p_product uuid, p_qty numeric)
returns void language plpgsql security definer set search_path='' as $$
declare t uuid;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,storekeeper}',p_branch) then raise exception 'not allowed'; end if;
  if p_qty is null or p_qty<=0 then raise exception 'invalid quantity'; end if;
  insert into public.stock values(t,p_branch,p_product,p_qty)
    on conflict(branch_id,product_id) do update set on_hand=public.stock.on_hand+excluded.on_hand;
  insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,created_by)
    values(t,p_branch,p_product,p_qty,'receipt',auth.uid());
end $$;
create function public.post_sale(p_branch uuid, p_key uuid, p_lines jsonb, p_tier public.price_tier default 'retail')
returns uuid language plpgsql security definer set search_path='' as $$
declare t uuid; s uuid; l record; pr record; base numeric; amt numeric; tot numeric:=0;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  if p_tier is distinct from 'retail' and not private.can(t,'{owner,manager}',p_branch) then raise exception 'tier needs manager'; end if;
  if coalesce(jsonb_array_length(p_lines),0)=0 then raise exception 'empty sale'; end if;
  insert into public.sales(tenant_id,branch_id,idempotency_key,created_by) values(t,p_branch,p_key,auth.uid())
    on conflict(tenant_id,idempotency_key) do nothing returning id into s;
  if s is null then
    select id into s from public.sales where tenant_id=t and idempotency_key=p_key and branch_id=p_branch;
    if s is null then raise exception 'key already used'; end if;
    return s;
  end if;
  for l in select * from jsonb_to_recordset(p_lines) as x(product_id uuid, unit text, qty numeric) order by product_id loop
    select factor, price into pr from public.product_prices
      where tenant_id=t and product_id=l.product_id and unit=l.unit and tier=p_tier;
    if not found or l.qty is null or l.qty<=0 then raise exception 'invalid line'; end if;
    base := round(l.qty*pr.factor,4);
    update public.stock set on_hand=on_hand-base
      where branch_id=p_branch and product_id=l.product_id and on_hand>=base;
    if not found then raise exception 'insufficient stock'; end if;
    amt := round(l.qty*pr.price,2); tot := tot+amt;
    insert into public.sale_lines(tenant_id,sale_id,product_id,unit,qty,unit_price,line_total)
      values(t,s,l.product_id,l.unit,l.qty,pr.price,amt);
    insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by)
      values(t,p_branch,l.product_id,-base,'sale',s,auth.uid());
  end loop;
  update public.sales set total=tot where id=s;
  return s;
end $$;
revoke execute on function public.receive_stock, public.post_sale from public, anon;
grant execute on function public.receive_stock, public.post_sale to authenticated;
