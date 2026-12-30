alter table public.supplier_payments add paid_from text not null default '1020';
alter table public.stock_movements add unit_cost numeric(14,4);
create function private.stamp_cost() returns trigger language plpgsql security definer set search_path='' as $$
begin select cost into new.unit_cost from public.product_costs where product_id=new.product_id; return new; end $$;
create trigger stamp_cost before insert on public.stock_movements for each row execute function private.stamp_cost();
create table public.accounts(tenant_id uuid references public.tenants, code text not null check(code ~ '^[1-6][0-9]{3}$'), name text not null, unique nulls not distinct(tenant_id,code));
insert into public.accounts(code,name) select split_part(x,' ',1), substr(x,6) from unnest(array['1000 Cash','1010 M-Pesa','1020 Bank','1100 Customer debts','1200 Inventory','1290 Stock between branches','1300 VAT on purchases',
 '2000 Supplier debts','2100 VAT on sales','2200 Payroll and statutory payable','2300 Loans','3000 Owner capital and opening balances','3100 Owner drawings','4000 Sales','4100 Delivery income','4200 Service income','4900 Other income',
 '5000 Cost of goods sold','5100 Stock damage, loss and adjustments','6010 Rent','6020 Salaries and wages','6030 Electricity and water','6040 Transport and fuel','6050 Repairs and maintenance','6060 Internet and communication','6070 Marketing','6080 Taxes and statutory','6090 Miscellaneous','6100 Bad debts written off']) x;
create table public.journals(id uuid primary key, tenant_id uuid not null references public.tenants, branch_id uuid, day date not null, memo text not null check(length(memo)>2),
  debit text not null, credit text not null check(credit<>debit), amount numeric(14,2) not null check(amount>0), status text not null check(status in('posted','pending','rejected')),
  created_by uuid not null, decided_by uuid, foreign key(tenant_id,branch_id) references public.branches(tenant_id,id));
create table public.period_locks(tenant_id uuid primary key references public.tenants, locked_to date not null);
alter table public.accounts enable row level security; alter table public.journals enable row level security; alter table public.period_locks enable row level security;
revoke all on public.accounts, public.journals, public.period_locks from anon, authenticated;
grant select, insert on public.accounts to authenticated; grant select on public.journals, public.period_locks to authenticated;
create policy read on public.accounts for select to authenticated using (tenant_id is null or private.can(tenant_id,'{owner,manager}'));
create policy ins on public.accounts for insert to authenticated with check (private.can(tenant_id,'{owner}'));
create policy read on public.journals for select to authenticated using (private.can(tenant_id,'{owner}') or created_by=auth.uid());
create policy read on public.period_locks for select to authenticated using (private.can(tenant_id,'{owner,manager}'));
create trigger audit after insert or update on public.journals for each row execute function private.audit();
create trigger audit after insert or update on public.period_locks for each row execute function private.audit();

-- signed amounts: debit positive, credit negative
create function private.ledger(t uuid) returns table(day date, branch uuid, acc text, amt numeric, memo text) language sql stable security definer set search_path='' as $$
with s as (select s.id,s.branch_id,s.total,(s.created_at at time zone 'Africa/Nairobi')::date d,
    (select coalesce(sum(vat_amount),0) from public.sale_lines l where l.sale_id=s.id) vat from public.sales s where s.tenant_id=t)
select s.d,s.branch_id,v.a,v.m,'Sale '||left(s.id::text,8) from s, lateral(values('1100',s.total),('4000',s.vat-s.total),('2100',-s.vat)) v(a,m)
union all select s.d,s.branch_id,v.a,v.m,'Cost of sale' from s join public.sale_lines l on l.sale_id=s.id join public.line_costs c on c.line_id=l.id, lateral(values('5000',c.cost),('1200',-c.cost)) v(a,m)
union all select (p.created_at at time zone 'Africa/Nairobi')::date,s.branch_id,v.a,v.m,'Payment '||coalesce(p.reference,'cash') from public.payments p join s on s.id=p.sale_id,
  lateral(values(case p.method when 'cash' then '1000' else '1010' end,p.amount),('1100',-p.amount)) v(a,m)
union all select (r.created_at at time zone 'Africa/Nairobi')::date,s.branch_id,v.a,v.m,'Return: '||r.reason from public.returns r join s on s.id=r.sale_id,
  lateral(select coalesce(round(r.value*s.vat/nullif(s.total,0),2),0) x) q, lateral(values('4000',r.value-q.x),('2100',q.x),('1100',r.refund-r.value),(case r.method when 'cash' then '1000' else '1010' end,-r.refund)) v(a,m)
union all select (e.created_at at time zone 'Africa/Nairobi')::date,e.branch_id,v.a,v.m,'Expense: '||e.category from public.expenses e,
  lateral(values(case when e.category ~* 'rent' then '6010' when e.category ~* 'salar|wage' then '6020' when e.category ~* 'electric|water' then '6030' when e.category ~* 'transport|fuel' then '6040'
    when e.category ~* 'repair|maint' then '6050' when e.category ~* 'internet|airtime|phone' then '6060' when e.category ~* 'market|advert' then '6070' when e.category ~* 'tax|licen' then '6080' else '6090' end,e.amount),
    (case when e.from_till then '1000' else '1020' end,-e.amount)) v(a,m) where e.tenant_id=t
union all select (m.created_at at time zone 'Africa/Nairobi')::date,m.branch_id,v.a,v.m,m.reason from public.stock_movements m left join public.product_costs c on c.product_id=m.product_id
  left join public.goods_receipts g on g.id=m.ref and m.reason='goods_received',
  lateral(select round(m.qty*coalesce((select avg(unit_cost) from public.po_lines l where l.po_id=g.po_id and l.product_id=m.product_id),m.unit_cost,c.cost,0),2) x) q,
  lateral(values('1200',q.x),(case when m.reason='goods_received' then '2000' when m.reason='supplier_return' then '2000' when m.reason='return' then '5000' when m.reason like 'transfer%' then '1290' when m.reason='receipt' then '3000' else '5100' end,-q.x)) v(a,m)
  where m.tenant_id=t and m.reason not in('sale','offline_sale')
union all select (p.created_at at time zone 'Africa/Nairobi')::date,null,v.a,v.m,'Supplier payment' from public.supplier_payments p, lateral(values('2000',p.amount),(p.paid_from,-p.amount)) v(a,m) where p.tenant_id=t
union all select j.day,j.branch_id,v.a,v.m,j.memo from public.journals j, lateral(values(j.debit,j.amount),(j.credit,-j.amount)) v(a,m) where j.tenant_id=t and j.status='posted' $$;
revoke execute on function private.ledger from public;

create function public.books(p_tenant uuid, p_from date, p_to date, p_branch uuid default null) returns table(code text, name text, period numeric, balance numeric)
language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  return query select l.acc, max(a.name), coalesce(sum(l.amt) filter(where l.day>=p_from),0), sum(l.amt) from private.ledger(p_tenant) l
    left join public.accounts a on a.code=l.acc and (a.tenant_id is null or a.tenant_id=p_tenant)
    where l.day<=p_to and (p_branch is null or l.branch=p_branch) group by l.acc having sum(l.amt)<>0 or sum(l.amt) filter(where l.day>=p_from)<>0 order by l.acc;
end $$;
create function public.general_ledger(p_tenant uuid, p_code text, p_from date, p_to date, p_branch uuid default null) returns table(day date, memo text, amount numeric)
language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  return query select l.day,l.memo,l.amt from private.ledger(p_tenant) l where l.acc=p_code and l.day between p_from and p_to and l.amt<>0 and (p_branch is null or l.branch=p_branch) order by l.day limit 500;
end $$;
create function public.debt_ageing(p_tenant uuid) returns table(customer text, d30 numeric, d60 numeric, d90 numeric, older numeric)
language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  return query with x as (select coalesce(c.name,'Unnamed') n, current_date-s.created_at::date age, s.total-coalesce((select sum(amount) from public.payments where sale_id=s.id),0)-coalesce((select sum(value-refund) from public.returns where sale_id=s.id),0) due
    from public.sales s left join public.customers c on c.id=s.customer_id where s.tenant_id=p_tenant)
  select n, coalesce(sum(due) filter(where age<=30),0), coalesce(sum(due) filter(where age between 31 and 60),0), coalesce(sum(due) filter(where age between 61 and 90),0), coalesce(sum(due) filter(where age>90),0) from x where due>0 group by n order by n;
end $$;
create function public.post_journal(p_key uuid, p_tenant uuid, p_branch uuid, p_day date, p_memo text, p_debit text, p_credit text, p_amount numeric) returns text
language plpgsql security definer set search_path='' as $$
declare st text;
begin
  if not private.can(p_tenant,'{owner,manager}',p_branch) then raise exception 'not allowed'; end if;
  if p_day<=(select locked_to from public.period_locks where tenant_id=p_tenant) then raise exception 'that period is closed'; end if;
  if (select count(distinct code) from public.accounts where code in(p_debit,p_credit) and (tenant_id is null or tenant_id=p_tenant))<>2 then raise exception 'choose two different accounts'; end if;
  st := case when private.can(p_tenant,'{owner}') then 'posted' else 'pending' end;
  insert into public.journals(id,tenant_id,branch_id,day,memo,debit,credit,amount,status,created_by) values(p_key,p_tenant,p_branch,p_day,p_memo,p_debit,p_credit,p_amount,st,auth.uid()) on conflict do nothing;
  return st;
end $$;
create function public.decide_journal(p_id uuid, p_ok boolean) returns void language plpgsql security definer set search_path='' as $$
declare j public.journals;
begin
  select * into j from public.journals where id=p_id for update;
  if not found or not private.can(j.tenant_id,'{owner}') then raise exception 'owner only'; end if;
  if p_ok and j.day<=(select locked_to from public.period_locks where tenant_id=j.tenant_id) then raise exception 'that period is closed'; end if;
  update public.journals set status=case when p_ok then 'posted' else 'rejected' end, decided_by=auth.uid() where id=p_id and status='pending';
end $$;
create function public.close_period(p_tenant uuid, p_to date) returns void language plpgsql security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  if p_to>current_date-8 then raise exception 'close only up to 8 days ago, so offline sales can arrive'; end if;
  insert into public.period_locks values(p_tenant,p_to) on conflict(tenant_id) do update set locked_to=greatest(public.period_locks.locked_to,excluded.locked_to);
end $$;
revoke execute on function public.books, public.general_ledger, public.debt_ageing, public.post_journal, public.decide_journal, public.close_period from public, anon;
grant execute on function public.books, public.general_ledger, public.debt_ageing, public.post_journal, public.decide_journal, public.close_period to authenticated;
