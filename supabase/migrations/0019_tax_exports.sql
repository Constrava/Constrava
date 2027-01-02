insert into public.accounts(code,name) values('1500','Equipment, vehicles and other fixed assets');
alter table public.customers add kra_pin text;
alter table public.supplier_invoices add supplier_pin text, add vat numeric(14,2) not null default 0 check(vat>=0 and vat<=amount);
create function public.tax_export(p_tenant uuid, p_kind text, p_from date, p_to date) returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not private.can(p_tenant,'{owner}') then raise exception 'owner only'; end if;
  if p_kind='sales' then return query
    select to_jsonb(x) from (select (s.created_at at time zone 'Africa/Nairobi')::date as date, left(s.id::text,8) as receipt, c.name as customer, c.kra_pin as customer_pin,
      case when l.vat_rate>0 then 'standard' when l.vat_rate=0 then 'zero rated' when p.tax_class='exempt' then 'exempt' else 'VAT not charged' end as tax_class,
      coalesce(l.vat_rate,0) as rate, sum(l.line_total-l.vat_amount) as net, sum(l.vat_amount) as vat, sum(l.line_total) as gross
      from public.sales s join public.sale_lines l on l.sale_id=s.id join public.products p on p.id=l.product_id left join public.customers c on c.id=s.customer_id
      where s.tenant_id=p_tenant and (s.created_at at time zone 'Africa/Nairobi')::date between p_from and p_to group by s.id,c.name,c.kra_pin,5,6 order by 1,2) x;
  elsif p_kind='returns' then return query
    select to_jsonb(x) from (select (r.created_at at time zone 'Africa/Nairobi')::date as date, left(r.sale_id::text,8) as receipt, r.reason,
      r.value-round(r.value*l.vat_amount/nullif(l.line_total,0),2) as net, coalesce(round(r.value*l.vat_amount/nullif(l.line_total,0),2),0) as vat, r.value as gross
      from public.returns r join public.sale_lines l on l.id=r.line_id where r.tenant_id=p_tenant and (r.created_at at time zone 'Africa/Nairobi')::date between p_from and p_to order by 1) x;
  elsif p_kind='purchases' then return query
    select to_jsonb(x) from (select i.day as date, s.name as supplier, i.supplier_pin, i.number as invoice, i.amount-i.vat as net, i.vat, i.amount as gross
      from public.supplier_invoices i join public.suppliers s on s.id=i.supplier_id where i.tenant_id=p_tenant and i.day between p_from and p_to order by 1) x;
  elsif p_kind='payroll' then return query
    select to_jsonb(x) from (select to_char(r.month,'YYYY-MM') as month, e.kra_pin, p.name, p.gross, p.nssf as nssf_employee, p.nssf as nssf_employer, p.shif,
      p.housing as housing_employee, p.housing as housing_employer, p.gross-p.nssf-p.shif-p.housing as taxable_pay, p.paye, p.net
      from public.payslips p join public.payroll_runs r on r.id=p.run_id join public.employees e on e.id=p.employee_id
      where p.tenant_id=p_tenant and r.status<>'draft' and r.month between date_trunc('month',p_from)::date and p_to order by r.month,p.name) x;
  else raise exception 'unknown export';
  end if;
end $$;
revoke execute on function public.tax_export from public, anon;
grant execute on function public.tax_export to authenticated;
