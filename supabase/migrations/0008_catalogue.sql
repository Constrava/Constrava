alter table public.products add category text check(length(category)<=40),
  add image_path text check(image_path like tenant_id::text||'/%');
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
  values('products','products',true,2097152,array['image/jpeg','image/png','image/webp']);
create policy product_photo_insert on storage.objects for insert to authenticated
  with check (bucket_id='products' and private.can(((storage.foldername(name))[1])::uuid,'{owner,manager}'));
create or replace function public.shop_get(p_key text) returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('brand',s.brand,'colour',s.colour,'phone',s.phone,'about',s.about,
    'branches',(select jsonb_agg(jsonb_build_object('id',b.id,'name',b.name) order by b.name) from public.branches b where b.tenant_id=s.tenant_id),
    'products',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.base_unit,'price',r.price,'category',p.category,'image',p.image_path,
        'in',(select coalesce(jsonb_agg(k.branch_id),'[]') from public.stock k where k.product_id=p.id and k.on_hand>0)) order by p.name),'[]')
      from public.products p join public.product_prices r on r.product_id=p.id and r.unit=p.base_unit and r.tier='retail' where p.tenant_id=s.tenant_id))
  from private.shop(p_key) s where s.tenant_id is not null $$;
