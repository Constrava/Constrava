insert into public.accounts(code,name) values('1150','Staff advances');
create table public.payroll_rates(tenant_id uuid primary key references public.tenants, config jsonb not null);
create table public.employees(id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants, name text not null check(length(name)>1),
  kra_pin text, phone text, basic numeric(14,2) not null check(basic>=0), allowances numeric(14,2) not null default 0 check(allowances>=0),
  deductions numeric(14,2) not null default 0 check(deductions>=0), active boolean not null default true, unique(tenant_id,id));
create table public.payroll_runs(id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants, month date not null,
  status text not null default 'draft' check(status in('draft','approved','paid')), unique(tenant_id,month));
create table public.payslips(run_id uuid not null references public.payroll_runs on delete cascade, tenant_id uuid not null, employee_id uuid not null, name text not null,
  gross numeric(14,2), nssf numeric(14,2), shif numeric(14,2), housing numeric(14,2), paye numeric(14,2), advance numeric(14,2), other numeric(14,2),
  net numeric(14,2) not null check(net>=0), employer numeric(14,2), primary key(run_id,employee_id), foreign key(tenant_id,employee_id) references public.employees(tenant_id,id));
create table public.advances(id uuid primary key, tenant_id uuid not null, employee_id uuid not null, amount numeric(14,2) not null check(amount>0),
  run_id uuid references public.payroll_runs, created_at timestamptz not null default now(), foreign key(tenant_id,employee_id) references public.employees(tenant_id,id));
do $$ declare t text; begin
  foreach t in array array['payroll_rates','employees','payroll_runs','payslips','advances'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format($p$create policy owner_only on public.%I to authenticated using (private.can(tenant_id,'{owner}')) with check (private.can(tenant_id,'{owner}'))$p$, t);
  end loop;
end $$;
grant insert, update on public.employees, public.payroll_rates to authenticated;
create trigger audit after insert or update on public.employees for each row execute function private.audit();
create trigger audit after insert or update on public.payroll_rates for each row execute function private.audit();

create function public.give_advance(p_key uuid, p_employee uuid, p_amount numeric, p_from text) returns void language plpgsql security definer set search_path='' as $$
declare e public.employees;
begin
  select * into e from public.employees where id=p_employee;
  if not found or not private.can(e.tenant_id,'{owner}') then raise exception 'owner only'; end if;
  if p_from not in('1000','1010','1020') then raise exception 'choose cash, M-Pesa or bank'; end if;
  insert into public.advances(id,tenant_id,employee_id,amount) values(p_key,e.tenant_id,e.id,p_amount) on conflict do nothing;
  if found then perform public.post_journal(p_key,e.tenant_id,null,current_date,'Advance: '||e.name,'1150',p_from,p_amount); end if;
end $$;
-- defaults: rates as published for 2026. Owners can override them in payroll_rates.
create function public.run_payroll(p_tenant uuid, p_month date) returns uuid language plpgsql security definer set search_path='' as $$
declare r uuid; c jsonb; e record; g numeric; n numeric; s numeric; h numeric; taxable numeric; tax numeric; low numeric; band jsonb; adv numeric; m date := date_trunc('month',p_month)::date;
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  c := '{"bands":[[24000,10],[32333,25],[500000,30],[800000,32.5],[null,35]],"relief":2400,"nssf_rate":6,"nssf_cap":108000,"shif_rate":2.75,"shif_min":300,"housing_rate":1.5,"nita":50}'::jsonb
    || coalesce((select config from public.payroll_rates where tenant_id=p_tenant),'{}');
  insert into public.payroll_runs(tenant_id,month) values(p_tenant,m) on conflict do nothing;
  select id into r from public.payroll_runs where tenant_id=p_tenant and month=m and status='draft' for update;
  if not found then raise exception 'that month is already approved'; end if;
  delete from public.payslips where run_id=r;
  for e in select * from public.employees where tenant_id=p_tenant and active and basic+allowances>0 order by name loop
    g := e.basic+e.allowances;
    n := round(least(g,(c->>'nssf_cap')::numeric)*(c->>'nssf_rate')::numeric/100,2);
    s := greatest(round(g*(c->>'shif_rate')::numeric/100,2),(c->>'shif_min')::numeric);
    h := round(g*(c->>'housing_rate')::numeric/100,2);
    taxable := greatest(g-n-s-h,0); tax := 0; low := 0;
    for band in select * from jsonb_array_elements(c->'bands') loop
      tax := tax + greatest(least(taxable,coalesce((band->>0)::numeric,taxable))-low,0)*(band->>1)::numeric/100;
      low := coalesce((band->>0)::numeric,low);
    end loop;
    tax := greatest(round(tax-(c->>'relief')::numeric,2),0);
    select coalesce(sum(amount),0) into adv from public.advances where employee_id=e.id and run_id is null;
    if g-n-s-h-tax-adv-e.deductions<0 then raise exception '%: advances and deductions exceed pay', e.name; end if;
    insert into public.payslips values(r,p_tenant,e.id,e.name,g,n,s,h,tax,adv,e.deductions,g-n-s-h-tax-adv-e.deductions,n+h+(c->>'nita')::numeric);
  end loop;
  return r;
end $$;
create function public.approve_payroll(p_run uuid) returns void language plpgsql security definer set search_path='' as $$
declare r public.payroll_runs; g numeric; er numeric; adv numeric; label text;
begin
  select * into r from public.payroll_runs where id=p_run for update;
  if not found or not private.can(r.tenant_id,'{owner}') then raise exception 'owner only'; end if;
  if r.status<>'draft' then return; end if;
  select sum(gross), sum(employer), sum(advance) into g, er, adv from public.payslips where run_id=p_run;
  if g is null then raise exception 'nothing to approve'; end if;
  if exists(select 1 from public.payslips p where p.run_id=p_run and p.advance<>(select coalesce(sum(amount),0) from public.advances a where a.employee_id=p.employee_id and a.run_id is null))
    then raise exception 'advances changed: recalculate first'; end if;
  label := to_char(r.month,'Mon YYYY');
  perform public.post_journal(gen_random_uuid(),r.tenant_id,null,current_date,'Gross pay '||label,'6020','2200',g);
  perform public.post_journal(gen_random_uuid(),r.tenant_id,null,current_date,'Employer contributions '||label,'6020','2200',er);
  if adv>0 then perform public.post_journal(gen_random_uuid(),r.tenant_id,null,current_date,'Advances recovered '||label,'2200','1150',adv); end if;
  update public.advances a set run_id=p_run where a.run_id is null and a.employee_id in(select employee_id from public.payslips where run_id=p_run);
  update public.payroll_runs set status='approved' where id=p_run;
end $$;
create function public.pay_payroll(p_run uuid, p_from text) returns void language plpgsql security definer set search_path='' as $$
declare r public.payroll_runs; n numeric;
begin
  select * into r from public.payroll_runs where id=p_run for update;
  if not found or not private.can(r.tenant_id,'{owner}') then raise exception 'owner only'; end if;
  if r.status='paid' then return; end if;
  if r.status<>'approved' or p_from not in('1000','1010','1020') then raise exception 'approve first, then pay from cash, M-Pesa or bank'; end if;
  select sum(net) into n from public.payslips where run_id=p_run;
  if n>0 then perform public.post_journal(gen_random_uuid(),r.tenant_id,null,current_date,'Salaries paid '||to_char(r.month,'Mon YYYY'),'2200',p_from,n); end if;
  update public.payroll_runs set status='paid' where id=p_run;
end $$;
revoke execute on function public.give_advance, public.run_payroll, public.approve_payroll, public.pay_payroll from public, anon;
grant execute on function public.give_advance, public.run_payroll, public.approve_payroll, public.pay_payroll to authenticated;
