create table public.business_settings(tenant_id uuid primary key references public.tenants, legal_name text, tax_pin text, phone text, address text, footer text,
  vat_enabled boolean not null default false, vat_rate numeric(5,2) not null default 16 check(vat_rate between 0 and 50));
alter table public.business_settings enable row level security;
revoke all on public.business_settings from anon, authenticated;
grant select, insert, update on public.business_settings to authenticated;
create policy read on public.business_settings for select to authenticated using (private.can(tenant_id));
create policy ins on public.business_settings for insert to authenticated with check (private.can(tenant_id,'{owner}'));
create policy upd on public.business_settings for update to authenticated using (private.can(tenant_id,'{owner}')) with check (private.can(tenant_id,'{owner}'));
alter table public.products add barcode text, add tax_class text not null default 'standard' check(tax_class in('standard','zero','exempt')), add unique(tenant_id,barcode);
alter table public.sale_lines add vat_rate numeric(5,2), add vat_amount numeric(14,2) not null default 0;
create function private.set_vat() returns trigger language plpgsql security definer set search_path='' as $$
declare r numeric;
begin
  select case when p.tax_class='standard' then s.vat_rate when p.tax_class='zero' then 0 end into r
    from public.products p join public.business_settings s on s.tenant_id=p.tenant_id and s.vat_enabled where p.id=new.product_id;
  new.vat_rate := r; new.vat_amount := coalesce(round(new.line_total*r/(100+r),2),0);
  return new;
end $$;
create trigger set_vat before insert on public.sale_lines for each row execute function private.set_vat();
create function public.checkout(p_key uuid, p_branch uuid, p_lines jsonb, p_tier public.price_tier, p_method text default null, p_amount numeric default null, p_reference text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare s uuid;
begin
  s := public.post_sale(p_branch,p_key,p_lines,p_tier);
  if p_method is not null then
    perform public.record_payment(s,p_key,p_method,least(p_amount,(select total from public.sales where id=s)),p_reference);
  end if;
  return s;
end $$;
revoke execute on function public.checkout from public, anon;
grant execute on function public.checkout to authenticated;
