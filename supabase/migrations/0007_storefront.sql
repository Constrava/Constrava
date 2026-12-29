create table public.storefronts(tenant_id uuid primary key references public.tenants, published boolean not null default false,
  brand text not null check(length(brand) between 2 and 60), colour text not null default '#f2c230' check(colour ~ '^#[0-9a-fA-F]{6}$'),
  phone text, about text, domain text unique);
create table public.web_orders(id uuid primary key, tenant_id uuid not null, branch_id uuid not null, name text not null check(length(name) between 2 and 60),
  phone text not null check(phone ~ '^\+?[0-9]{9,13}$'), fulfilment text not null check(fulfilment in('collect','delivery')), address text check(length(address)<=200),
  lines jsonb not null, total numeric(14,2) not null, status text not null default 'new' check(status in('new','accepted','rejected')),
  created_at timestamptz not null default now(), foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
alter table public.storefronts enable row level security; alter table public.web_orders enable row level security;
revoke all on public.storefronts, public.web_orders from anon, authenticated;
grant select, insert(tenant_id,published,brand,colour,phone,about), update(tenant_id,published,brand,colour,phone,about) on public.storefronts to authenticated;
grant select on public.web_orders to authenticated;
create policy own on public.storefronts to authenticated using (private.can(tenant_id,'{owner}')) with check (private.can(tenant_id,'{owner}'));
create policy read on public.web_orders for select to authenticated using (private.can(tenant_id,'{owner,manager,cashier}',branch_id));

create function private.shop(p_key text) returns public.storefronts language sql stable security definer set search_path='' as $$
  select s.* from public.storefronts s join public.tenants t on t.id=s.tenant_id
  where s.published and t.status='active' and (s.domain=lower(p_key) or t.slug=lower(p_key)) limit 1 $$;
create function public.shop_get(p_key text) returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('brand',s.brand,'colour',s.colour,'phone',s.phone,'about',s.about,
    'branches',(select jsonb_agg(jsonb_build_object('id',b.id,'name',b.name) order by b.name) from public.branches b where b.tenant_id=s.tenant_id),
    'products',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.base_unit,'price',r.price,
        'in',(select coalesce(jsonb_agg(k.branch_id),'[]') from public.stock k where k.product_id=p.id and k.on_hand>0)) order by p.name),'[]')
      from public.products p join public.product_prices r on r.product_id=p.id and r.unit=p.base_unit and r.tier='retail' where p.tenant_id=s.tenant_id))
  from private.shop(p_key) s where s.tenant_id is not null $$;
create function public.place_order(p_id uuid, p_shop text, p_branch uuid, p_name text, p_phone text, p_fulfilment text, p_address text, p_lines jsonb)
returns numeric language plpgsql security definer set search_path='' as $$
declare s public.storefronts; l record; pr numeric; tot numeric:=0; clean jsonb:='[]';
begin
  s := private.shop(p_shop);
  if s.tenant_id is null then raise exception 'shop not available'; end if;
  perform pg_advisory_xact_lock(hashtext(s.tenant_id::text));
  select total into tot from public.web_orders where id=p_id and tenant_id=s.tenant_id and phone=p_phone;
  if found then return tot; end if;
  tot := 0;
  if (select count(*) from public.web_orders where tenant_id=s.tenant_id and phone=p_phone and status='new')>=3
    or (select count(*) from public.web_orders where tenant_id=s.tenant_id and created_at>now()-interval '1 hour')>=50
    then raise exception 'too many orders, please call the shop'; end if;
  if coalesce(jsonb_array_length(p_lines),0) not between 1 and 30 then raise exception 'invalid cart'; end if;
  for l in select * from jsonb_to_recordset(p_lines) as x(product_id uuid, qty numeric) loop
    select r.price into pr from public.products p join public.product_prices r on r.product_id=p.id and r.unit=p.base_unit and r.tier='retail'
      where p.id=l.product_id and p.tenant_id=s.tenant_id;
    if not found or l.qty is null or l.qty<=0 or l.qty>10000 then raise exception 'invalid line'; end if;
    tot := tot+round(l.qty*pr,2);
    clean := clean || (select jsonb_build_object('product_id',p.id,'name',p.name,'unit',p.base_unit,'qty',l.qty) from public.products p where p.id=l.product_id);
  end loop;
  insert into public.web_orders(id,tenant_id,branch_id,name,phone,fulfilment,address,lines,total)
    values(p_id,s.tenant_id,p_branch,p_name,p_phone,p_fulfilment,p_address,clean,tot);
  return tot;
end $$;
create function public.decide_order(p_order uuid, p_accept boolean) returns void language plpgsql security definer set search_path='' as $$
declare o public.web_orders; sale uuid;
begin
  select * into o from public.web_orders where id=p_order for update;
  if not found or not private.can(o.tenant_id,'{owner,manager,cashier}',o.branch_id) then raise exception 'not allowed'; end if;
  if o.status<>'new' then return; end if;
  if p_accept then
    sale := public.post_sale(o.branch_id,o.id,o.lines);
    if (select total from public.sales where id=sale)<>o.total then raise exception 'prices changed since this order: call the customer'; end if;
  end if;
  update public.web_orders set status=case when p_accept then 'accepted' else 'rejected' end where id=o.id;
end $$;
revoke execute on function public.shop_get, public.place_order, public.decide_order from public, anon, authenticated;
grant execute on function public.shop_get, public.place_order to anon, authenticated;
grant execute on function public.decide_order to authenticated;
