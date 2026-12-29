create function public.create_business(p_name text, p_slug text, p_branch text)
returns uuid language plpgsql security definer set search_path='' as $$
declare t uuid; u uuid := auth.uid();
begin
  if u is null then raise exception 'sign in first'; end if;
  perform pg_advisory_xact_lock(hashtext(u::text));
  if exists(select 1 from public.memberships where user_id=u) then raise exception 'already in a business'; end if;
  insert into public.tenants(name,slug) values(p_name,p_slug) returning id into t;
  insert into public.branches(tenant_id,name) values(t,p_branch);
  insert into public.memberships(tenant_id,user_id,role) values(t,u,'owner');
  return t;
end $$;
revoke execute on function public.create_business from public, anon;
grant execute on function public.create_business to authenticated;
