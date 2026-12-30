create table public.offline_flags(id bigint generated always as identity primary key, tenant_id uuid not null, branch_id uuid not null,
  sale_id uuid not null references public.sales, detail text not null, resolved_at timestamptz);
alter table public.offline_flags enable row level security; revoke all on public.offline_flags from anon, authenticated;
grant select, update(resolved_at) on public.offline_flags to authenticated;
create policy read on public.offline_flags for select to authenticated using (private.can(tenant_id,'{owner,manager}',branch_id));
create policy resolve on public.offline_flags for update to authenticated using (private.can(tenant_id,'{owner,manager}',branch_id)) with check (private.can(tenant_id,'{owner,manager}',branch_id));
create function public.offline_sale(p_key uuid, p_branch uuid, p_lines jsonb, p_sold_at timestamptz)
returns uuid language plpgsql security definer set search_path='' as $$
declare t uuid; s uuid; l record; pr record; have numeric; base numeric; amt numeric; tot numeric := 0;
begin
  select tenant_id into t from public.branches where id=p_branch;
  if not private.can(t,'{owner,manager,cashier}',p_branch) then raise exception 'not allowed'; end if;
  if coalesce(jsonb_array_length(p_lines),0)=0 then raise exception 'empty sale'; end if;
  insert into public.sales(tenant_id,branch_id,idempotency_key,created_by,created_at)
    values(t,p_branch,p_key,auth.uid(),greatest(least(p_sold_at,now()),now()-interval '7 days'))
    on conflict(tenant_id,idempotency_key) do nothing returning id into s;
  if s is null then
    select id into s from public.sales where tenant_id=t and idempotency_key=p_key and branch_id=p_branch;
    if s is null then raise exception 'key already used'; end if;
    return s;
  end if;
  for l in select * from jsonb_to_recordset(p_lines) as x(product_id uuid, unit text, qty numeric, price numeric) order by product_id loop
    select r.factor, r.price, p.name into pr from public.product_prices r join public.products p on p.id=r.product_id
      where r.tenant_id=t and r.product_id=l.product_id and r.unit=l.unit and r.tier='retail';
    if not found or l.qty is null or l.qty<=0 or l.price is null or l.price<0 then raise exception 'invalid line'; end if;
    base := round(l.qty*pr.factor,4); amt := round(l.qty*l.price,2); tot := tot+amt;
    select on_hand into have from public.stock where branch_id=p_branch and product_id=l.product_id for update;
    have := coalesce(have,0);
    update public.stock set on_hand=on_hand-least(base,have) where branch_id=p_branch and product_id=l.product_id;
    insert into public.sale_lines(tenant_id,sale_id,product_id,unit,qty,unit_price,line_total) values(t,s,l.product_id,l.unit,l.qty,l.price,amt);
    insert into public.stock_movements(tenant_id,branch_id,product_id,qty,reason,ref,created_by)
      values(t,p_branch,l.product_id,-least(base,have),'offline_sale',s,auth.uid());
    if base>have then insert into public.offline_flags(tenant_id,branch_id,sale_id,detail) values(t,p_branch,s,pr.name||': sold '||base||' with '||have||' in stock. Count it.'); end if;
    if l.price<>pr.price then insert into public.offline_flags(tenant_id,branch_id,sale_id,detail) values(t,p_branch,s,pr.name||': charged '||l.price||', current price '||pr.price); end if;
  end loop;
  update public.sales set total=tot where id=s;
  if tot>0 then perform public.record_payment(s,p_key,'cash',tot); end if;
  return s;
end $$;
revoke execute on function public.offline_sale from public, anon;
grant execute on function public.offline_sale to authenticated;
