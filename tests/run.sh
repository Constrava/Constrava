#!/usr/bin/env bash
# Run as the postgres user against a throwaway local database.
set -euo pipefail
cd "$(dirname "$0")/.."
dropdb --if-exists ct; createdb ct
P="psql -X -q -At -v ON_ERROR_STOP=1 -d ct"
$P <<'SQL'
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
grant usage on schema public to anon, authenticated;
create schema auth; create table auth.users(id uuid primary key, email text, email_confirmed_at timestamptz);
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('test.uid',true),'')::uuid$$;
grant usage on schema auth to authenticated;
create schema storage; create table storage.buckets(id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects(bucket_id text, name text); alter table storage.objects enable row level security;
create function storage.foldername(n text) returns text[] language sql as $$select string_to_array(n,'/')$$;
grant usage on schema storage to authenticated; grant insert on storage.objects to authenticated;
SQL
for f in supabase/migrations/*.sql; do $P -f "$f"; done
x=$($P -c "select has_function_privilege('authenticated','public.post_sale(uuid,uuid,jsonb,public.price_tier)','execute')")
[ "$x" = f ] && echo "PASS staff cannot bypass checkout" || { echo "FAIL post_sale exposed"; exit 1; }
$P -c "grant execute on function public.post_sale to authenticated" # only so the lower-level tests below can call it
U1=00000000-0000-0000-0000-000000000001; U2=00000000-0000-0000-0000-000000000002
T=10000000-0000-0000-0000-000000000001; B=20000000-0000-0000-0000-000000000001; I=30000000-0000-0000-0000-000000000001
$P <<SQL
insert into auth.users(id) values('$U1'),('$U2');
insert into tenants values('$T','Urbanmark','urbanmark'),(gen_random_uuid(),'Other','other');
insert into branches values('$B','$T','Main');
insert into memberships values('$T','$U1','owner',null);
insert into memberships select id,'$U2','owner',null from tenants where slug='other';
insert into products values('$I','$T','CEM','Cement','bag');
insert into product_prices values('$T','$I','bag',1,'retail',800);
SQL
as(){ $P -c "set test.uid='$1'" -c "set role authenticated" -c "$2"; }
check(){ [ "$2" = "$3" ] && echo "PASS $1" || { echo "FAIL $1: got $2, want $3"; exit 1; }; }
denied(){ if as "$2" "$3" >/dev/null 2>&1; then echo "FAIL $1"; exit 1; else echo "PASS $1"; fi; }
sell(){ echo "select post_sale('$B','$1','[{\"product_id\":\"$I\",\"unit\":\"bag\",\"qty\":$2}]')"; }
as $U1 "select receive_stock('$B','$I',10)" >/dev/null
check "other tenant sees no products" "$(as $U2 'select count(*) from products')" 0
check "other tenant sees no stock" "$(as $U2 'select count(*) from stock')" 0
denied "other tenant cannot sell" $U2 "$(sell $(uuidgen) 1)"
denied "no direct stock edits" $U1 "update stock set on_hand=999"
K=$(uuidgen); A=$(as $U1 "$(sell $K 2)"); Z=$(as $U1 "$(sell $K 2)")
check "retry returns same sale" "$A" "$Z"
check "stock deducted once" "$(as $U1 'select on_hand::int from stock')" 8
as $U1 "$(sell $(uuidgen) 6)" >/dev/null 2>&1 & p1=$!
as $U1 "$(sell $(uuidgen) 6)" >/dev/null 2>&1 & p2=$!
ok=0; wait $p1 && ok=$((ok+1)); wait $p2 && ok=$((ok+1))
check "concurrent sales: only one succeeds" $ok 1
check "no oversell" "$(as $U1 'select on_hand::int from stock')" 2
$P -c "update tenants set status='suspended' where id='$T'"
check "suspended tenant locked out" "$(as $U1 'select count(*) from products')" 0
U3=00000000-0000-0000-0000-000000000003
$P -c "insert into auth.users(id) values('$U3')"
as $U3 "select create_business('New Shop','new-shop','Main')" >/dev/null
check "new owner sees only own business" "$(as $U3 'select count(*) from tenants')" 1
denied "cannot create a second business" $U3 "select create_business('Two','two-shop','Main')"
$P -c "update tenants set status='active' where id='$T'"
S=$($P -c "select id from sales where total=1600")
pay(){ echo "select record_payment('$S','$1','cash',$2)"; }
K=$(uuidgen); as $U1 "$(pay $K 1000)" >/dev/null; as $U1 "$(pay $K 1000)" >/dev/null
check "payment retry counted once" "$($P -c 'select sum(amount)::int from payments')" 1000
denied "cannot overpay" $U1 "$(pay $(uuidgen) 601)"
denied "other tenant cannot record payment" $U2 "$(pay $(uuidgen) 1)"
U4=00000000-0000-0000-0000-000000000004; B2=20000000-0000-0000-0000-000000000002
$P -c "insert into auth.users values('$U4','staff@test.invalid',null)"
as $U1 "insert into branches values('$B2','$T','Second')" >/dev/null
as $U1 "insert into invites(tenant_id,email,role,branch_id) values('$T','staff@test.invalid','cashier','$B2')" >/dev/null
check "unconfirmed email sees no invite" "$(as $U4 'select count(*) from my_invites()')" 0
$P -c "update auth.users set email_confirmed_at=now() where id='$U4'"
as $U4 "select accept_invite(id) from my_invites()" >/dev/null
denied "cashier cannot sell at another branch" $U4 "$(sell $(uuidgen) 1)"
denied "cashier cannot transfer" $U4 "select transfer_stock('$(uuidgen)','$B','$B2','$I',1)"
K=$(uuidgen); for n in 1 2; do as $U1 "select transfer_stock('$K','$B','$B2','$I',1)" >/dev/null; done
check "transfer retry moves once" "$($P -c "select on_hand::int from stock where branch_id='$B2'")" 1
as $U1 "select remove_staff('$T','$U4')" >/dev/null
check "removed staff lose access" "$(as $U4 'select count(*) from products')" 0
SP=$(uuidgen); PO=$(uuidgen); G=$(uuidgen)
as $U1 "insert into suppliers(id,tenant_id,name) values('$SP','$T','Test supplier')" >/dev/null
as $U1 "select create_order('$PO','$B','$SP','[{\"product_id\":\"$I\",\"qty\":10,\"unit_cost\":600}]')" >/dev/null
L=$($P -c "select id from po_lines where po_id='$PO'")
rec(){ echo "select receive_goods('$1','$PO','[{\"line_id\":$L,\"qty\":$2}]')"; }
as $U1 "$(rec $G 4)" >/dev/null; as $U1 "$(rec $G 4)" >/dev/null
check "goods receipt retry counted once" "$($P -c "select received::int from po_lines where id=$L")" 4
denied "cannot receive more than ordered" $U1 "$(rec $(uuidgen) 7)"
check "owed only for goods received" "$(as $U1 'select balance::int from supplier_balances')" 2400
denied "cannot overpay supplier" $U1 "select pay_supplier('$(uuidgen)','$SP',2401)"
check "other tenant sees no balances" "$(as $U2 'select count(*) from supplier_balances')" 0
as $U1 "select pay_supplier('$(uuidgen)','$SP',1000)" >/dev/null
check "valid payment reduces balance" "$(as $U1 'select balance::int from supplier_balances')" 1400
LN=$($P -c "select id from sale_lines where sale_id='$S'"); R=$(uuidgen)
ret(){ echo "select process_return('$1',$LN,$2,'cash','damaged bag',true)"; }
before=$($P -c "select on_hand::int from stock where branch_id='$B'")
as $U1 "$(ret $R 1)" >/dev/null; as $U1 "$(ret $R 1)" >/dev/null
check "return retry restocks once" "$($P -c "select on_hand::int-$before from stock where branch_id='$B'")" 1
check "refund only what was overpaid" "$($P -c "select refund::int from returns")" 200
denied "cannot return more than sold" $U1 "$(ret $(uuidgen) 2)"
denied "return lowers what can still be paid" $U1 "$(pay $(uuidgen) 1)"
check "cash-up variance" "$(as $U1 "select close_cash('$(uuidgen)','$B',750)::int")" -50
check "cash not counted twice" "$(as $U1 "select close_cash('$(uuidgen)','$B',0)::int")" 0
denied "cannot adjust below zero" $U1 "select adjust_stock('$(uuidgen)','$B','$I',-999,'count')"
$P -c "grant usage on schema public to anon"
as $U1 "insert into storefronts(tenant_id,brand,published) values('$T','Urbanmark Hardware',true)" >/dev/null
anon(){ $P -c "set role anon" -c "$1"; }
O=$(uuidgen); order="select place_order('$O','urbanmark','$B','Test Buyer','0700000000','collect',null,'[{\"product_id\":\"$I\",\"qty\":1}]')"
check "guest sees published shop" "$(anon "select shop_get('urbanmark')->>'brand'")" "Urbanmark Hardware"
check "unpublished shop hidden" "$(anon "select coalesce(shop_get('other')::text,'none')")" none
s0=$($P -c "select on_hand::int from stock where branch_id='$B'")
check "server prices the order" "$(anon "$order")" "800.00"
check "order takes no stock yet" "$($P -c "select on_hand::int from stock where branch_id='$B'")" "$s0"
if anon "select count(*) from web_orders" >/dev/null 2>&1; then echo "FAIL guests read orders"; exit 1; else echo "PASS guests cannot read orders"; fi
denied "other tenant cannot accept" $U2 "select decide_order('$O',true)"
as $U1 "select decide_order('$O',true)" >/dev/null; as $U1 "select decide_order('$O',true)" >/dev/null
check "accepting twice deducts once" "$($P -c "select on_hand::int from stock where branch_id='$B'")" $((s0-1))
up(){ echo "insert into storage.objects values('products','$T/x.jpg')"; }
denied "other tenant cannot upload my photos" $U2 "$(up)"
as $U1 "$(up)" >/dev/null && echo "PASS owner can upload a photo"
denied "photo path must be own folder" $U1 "update products set image_path='other/x.jpg' where id='$I'"
as $U1 "insert into business_settings(tenant_id,vat_enabled) values('$T',true)" >/dev/null
as $U1 "select receive_stock('$B','$I',10)" >/dev/null
L1="[{\"product_id\":\"$I\",\"unit\":\"bag\",\"qty\":1}]"; C=$(uuidgen)
co(){ echo "select checkout('$1','$B','$L1','retail',$2)"; }
S1=$(as $U1 "$(co $C "'cash',1000")"); as $U1 "$(co $C "'cash',1000")" >/dev/null
check "checkout retry pays once, capped at total" "$($P -c "select sum(amount)::int from payments where sale_id='$S1'")" 800
check "VAT taken from inclusive price" "$($P -c "select vat_amount from sale_lines where sale_id='$S1'")" 110.34
n=$($P -c 'select count(*) from sales')
denied "bad M-Pesa code rejects checkout" $U1 "$(co $(uuidgen) "'mpesa_manual',800,'x'")"
check "failed payment leaves no sale" "$($P -c 'select count(*) from sales')" "$n"
check "other tenant sees no settings" "$(as $U2 'select count(*) from business_settings')" 0
CU=$(uuidgen)
as $U1 "insert into customers(id,tenant_id,name,phone,credit_limit) values('$CU','$T','Test Contractor','0700000001',1000)" >/dev/null
credit(){ echo "select checkout('$1','$B','$L1','retail',null,null,null,$2)"; }
denied "no anonymous credit" $U1 "$(credit $(uuidgen) null)"
CK=$(uuidgen); as $U1 "$(credit $CK "'$CU'")" >/dev/null
as $U1 "$(credit $CK "'$CU'")" >/dev/null && echo "PASS credit sale retry accepted"
check "balance owed counted once" "$(as $U1 'select balance::int from customer_balances')" 800
denied "credit limit enforced" $U1 "$(credit $(uuidgen) "'$CU'")"
check "other tenant sees no customers" "$(as $U2 'select count(*) from customer_balances')" 0
$P -c "update customers set credit_limit=5000 where id='$CU'"; as $U1 "select receive_stock('$B','$I',5)" >/dev/null
as $U1 "$(credit $(uuidgen) "'$CU'")" >/dev/null
PK=$(uuidgen); pc(){ echo "select pay_customer('$1','$B','$CU','mpesa_manual',$2,'$3')"; }
as $U1 "$(pc $PK 1000 ABCDE12345)" >/dev/null; as $U1 "$(pc $PK 1000 ABCDE12345)" >/dev/null
check "one payment spread oldest first, once" "$($P -c "select string_agg(amount::int::text,',' order by amount desc) from payments where receipt_id='$PK'")" "800,200"
denied "M-Pesa code cannot be reused" $U1 "$(pc $(uuidgen) 100 ABCDE12345)"
denied "cannot pay more than owed" $U1 "$(pc $(uuidgen) 601 ABCDE12346)"
as $U1 "select close_cash('$(uuidgen)','$B',0)" >/dev/null
as $U1 "insert into expenses(id,tenant_id,branch_id,amount,category) values(gen_random_uuid(),'$T','$B',200,'Transport')" >/dev/null
check "till expense lowers expected cash" "$(as $U1 "select close_cash('$(uuidgen)','$B',0)::int")" 200
as $U1 "select save_quote('$(uuidgen)','$B','Site A','$L1','retail')" >/dev/null
check "quotation priced by server" "$($P -c 'select total::int from quotes')" 800
check "report totals expenses" "$(as $U1 "select (daily_report('$B',(now() at time zone 'Africa/Nairobi')::date)->>'expenses')::numeric::int")" 200
denied "other tenant cannot read report" $U2 "select daily_report('$B',current_date)"
P2=$(uuidgen); PO2=$(uuidgen)
as $U1 "insert into products(id,tenant_id,sku,name,base_unit) values('$P2','$T','NAIL','Nails','kg')" >/dev/null
as $U1 "insert into product_prices values('$T','$P2','kg',1,'retail',200)" >/dev/null
as $U1 "select create_order('$PO2','$B','$SP','[{\"product_id\":\"$P2\",\"qty\":20,\"unit_cost\":100}]')" >/dev/null
L2=$($P -c "select id from po_lines where po_id='$PO2'")
g(){ as $U1 "select receive_goods('$(uuidgen)','$PO2','[{\"line_id\":$L2,\"qty\":$1}]')"; }
g 10 >/dev/null
$P -c "update po_lines set unit_cost=130 where id=$L2"; g 5 >/dev/null
check "weighted average cost" "$($P -c "select cost::int from product_costs where product_id='$P2'")" 110
as $U1 "select checkout('$(uuidgen)','$B','[{\"product_id\":\"$P2\",\"unit\":\"kg\",\"qty\":2}]','retail','cash',400)" >/dev/null
check "sale records its cost" "$($P -c "select cost::int from line_costs order by line_id desc limit 1")" 220
owed=$(as $U1 "select balance::int from supplier_balances")
ret2="select return_to_supplier('$(uuidgen)',$L2,3,'bent nails')"; as $U1 "$ret2" >/dev/null; as $U1 "$ret2" >/dev/null
check "supplier return counted once" "$(as $U1 "select balance::int from supplier_balances")" $((owed-390))
as $U1 "select cancel_order('$PO2')" >/dev/null
denied "cancelled order cannot be received" $U1 "select receive_goods('$(uuidgen)','$PO2','[{\"line_id\":$L2,\"qty\":1}]')"
check "audit log records changes" "$($P -c "select count(*)>0 from audit_log where area='products' and actor='$U1'")" t
denied "audit log cannot be edited" $U1 "delete from audit_log"
check "other tenant sees no costs" "$(as $U2 'select count(*) from product_costs')" 0
D=00000000-0000-0000-0000-000000000009; DL=$(uuidgen)
$P -c "insert into auth.users(id) values('$D'); insert into memberships(tenant_id,user_id,role,branch_id) values('$T','$D','driver','$B')"
check "driver sees no sales" "$(as $D 'select count(*) from sales')" 0
check "driver sees no stock" "$(as $D 'select count(*) from stock')" 0
as $U1 "select schedule_delivery('$DL','$S1','Site A, Karatina','0700000001',current_date,null)" >/dev/null
check "driver sees no unassigned delivery" "$(as $D 'select count(*) from deliveries')" 0
denied "driver cannot update unassigned" $D "select update_delivery('$DL','dispatched')"
as $U1 "select schedule_delivery('$(uuidgen)','$S1','Site A, Karatina','0700000001',current_date,'$D')" >/dev/null
check "driver sees assigned delivery" "$(as $D 'select count(*) from deliveries')" 1
denied "cannot skip dispatch" $D "select update_delivery('$DL','delivered','Jane')"
as $D "select update_delivery('$DL','dispatched')" >/dev/null
denied "proof of delivery needs a name" $D "select update_delivery('$DL','delivered')"
as $D "select update_delivery('$DL','delivered','Jane')" >/dev/null
check "delivery completed" "$($P -c 'select status from deliveries')" delivered
denied "cannot reschedule a delivered sale" $U1 "select schedule_delivery('$(uuidgen)','$S1','Elsewhere','0700000001',current_date,null)"
have=$($P -c "select on_hand::int from stock where branch_id='$B' and product_id='$I'"); OK=$(uuidgen)
off(){ echo "select offline_sale('$1','$B','[{\"product_id\":\"$I\",\"unit\":\"bag\",\"qty\":$((have+2)),\"price\":750}]',now())"; }
as $U1 "$(off $OK)" >/dev/null; as $U1 "$(off $OK)" >/dev/null
check "offline sale kept when stock short, once" "$($P -c "select count(*) from sales where idempotency_key='$OK'")" 1
check "offline stock stops at zero" "$($P -c "select on_hand::int from stock where branch_id='$B' and product_id='$I'")" 0
check "shortage and price difference flagged" "$($P -c "select count(*) from offline_flags")" 2
check "offline cash recorded once" "$($P -c "select count(*) from payments where idempotency_key='$OK'")" 1
denied "other tenant cannot post offline sale" $U2 "$(off $(uuidgen))"
bk="books('$T','2000-01-01',current_date+1)"
check "ledger balances" "$(as $U1 "select sum(balance)=0 from $bk")" t
check "customer debts match sales" "$(as $U1 "select balance from $bk where code='1100'")" "$($P -c "select sum(total-coalesce((select sum(amount) from payments where sale_id=s.id),0)-coalesce((select sum(value-refund) from returns where sale_id=s.id),0)) from sales s where tenant_id='$T'")"
denied "other tenant cannot read books" $U2 "select * from $bk"
as $U1 "select post_journal('$(uuidgen)','$T',null,current_date,'Banked takings','1020','1000',500)" >/dev/null
check "deposit posts to bank" "$(as $U1 "select count(*) from general_ledger('$T','1020',current_date,current_date+1) where amount=500")" 1
denied "cannot close recent days" $U1 "select close_period('$T',current_date)"
as $U1 "select close_period('$T',current_date-30)" >/dev/null
denied "closed period rejects entries" $U1 "select post_journal('$(uuidgen)','$T',null,current_date-40,'Late entry','6010','1000',5)"
due=$(as $U1 "select balance::int from customer_balances where id='$CU'")
WS=$($P -c "select id from sales s where customer_id='$CU' and total>(select coalesce(sum(amount),0) from payments where sale_id=s.id) limit 1")
denied "other tenant cannot write off" $U2 "select write_off('$(uuidgen)','$WS',10)"
as $U1 "select write_off('$(uuidgen)','$WS',10)" >/dev/null
check "write-off lowers customer debt" "$(as $U1 "select balance::int from customer_balances where id='$CU'")" $((due-10))
check "write-off posts to bad debts" "$(as $U1 "select balance::int from $bk where code='6100'")" 10
check "books still balance" "$(as $U1 "select sum(balance)=0 from $bk")" t
owed=$(as $U1 "select balance from supplier_balances where id='$SP'")
check "statement matches supplier balance" "$(as $U1 "select sum(amount)=$owed from supplier_statement('$SP')")" t
check "ageing matches supplier balance" "$(as $U1 "select coalesce(sum(d30+d60+d90+older),0)=greatest($owed,0) from payables_ageing('$T')")" t
bank=$(as $U1 "select balance from $bk where code='1020'")
check "reconciliation shows difference" "$(as $U1 "select reconcile('$(uuidgen)','$T','1020',current_date+1,$bank+50)::int")" 50
E=$(uuidgen)
as $U1 "insert into employees(id,tenant_id,name,basic) values('$E','$T','Test Worker',100000)" >/dev/null
RUN=$(as $U1 "select run_payroll('$T','2026-11-15')")
check "PAYE on 100,000" "$($P -c "select paye from payslips")" 19308.35
check "net pay on 100,000" "$($P -c "select net from payslips")" 70441.65
denied "other tenant cannot run payroll" $U2 "select run_payroll('$T','2026-11-01')"
check "staff cannot see payslips" "$(as $D 'select count(*) from payslips')" 0
as $U1 "select give_advance('$(uuidgen)','$E',5000,'1000')" >/dev/null
denied "stale draft cannot be approved" $U1 "select approve_payroll('$RUN')"
as $U1 "select run_payroll('$T','2026-11-01')" >/dev/null; as $U1 "select approve_payroll('$RUN')" >/dev/null; as $U1 "select approve_payroll('$RUN')" >/dev/null
as $U1 "select pay_payroll('$RUN','1020')" >/dev/null
check "advance cleared" "$(as $U1 "select coalesce(sum(balance),0)::int from $bk where code='1150'")" 0
check "payable equals statutory and employer amounts" "$(as $U1 "select -balance from $bk where code='2200'")" "$($P -c 'select nssf+shif+housing+paye+other+employer from payslips')"
check "books balance after payroll" "$(as $U1 "select sum(balance)=0 from $bk")" t
ex(){ echo "tax_export('$T','$1','2000-01-01',current_date+1)"; }
vs=$(as $U1 "select coalesce(sum((j->>'vat')::numeric),0) from $(ex sales) j"); vr=$(as $U1 "select coalesce(sum((j->>'vat')::numeric),0) from $(ex returns) j")
check "VAT schedules agree with ledger" "$(as $U1 "select abs(-balance-($vs-$vr))<1 from $bk where code='2100'")" t
check "payroll schedule has approved month" "$(as $U1 "select count(*) from $(ex payroll) j")" 1
denied "other tenant cannot export" $U2 "select * from $(ex sales)"
denied "manager or staff cannot export" $D "select * from $(ex payroll)"
as $U1 "select set_mpesa('$T','sandbox','174379','','consumer-key-x','consumer-secret-x','passkey-xxxxxx')" >/dev/null
denied "keys cannot be read back" $U1 "select consumer_secret from mpesa_settings"
MR=$(uuidgen); st(){ echo "select start_mpesa('$1','$B','254700000001',800)"; }
check "prompt created once" "$(as $U1 "$(st $MR)")$(as $U1 "$(st $MR)")" tf
denied "no second prompt while waiting" $U1 "$(st $(uuidgen))"
denied "callback token not readable" $U1 "select token from mpesa_requests"
as $U1 "select receive_stock('$B','$I',3)" >/dev/null
$P -c "update mpesa_requests set status='paid', receipt='QWERTY1234' where id='$MR'"
as $U1 "select checkout('$(uuidgen)','$B','$L1','retail','mpesa_manual',800,'QWERTY1234')" >/dev/null
check "confirmed code marks payment verified" "$($P -c "select verified from payments where reference='QWERTY1234'")" t
denied "confirmed money cannot be spent twice" $U1 "select checkout('$(uuidgen)','$B','$L1','retail','mpesa_manual',800,'QWERTY1234')"
