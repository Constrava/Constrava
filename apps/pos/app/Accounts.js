'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }
const today = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Africa/Nairobi' })
const csv = (name, rows) => { if (!rows.length) return
  const cell = v => `"${String(v ?? '').replace(/^(?=[=+@]|-\D)/, "'").replace(/"/g, '""')}"`, a = document.createElement('a')
  a.href = URL.createObjectURL(new Blob([[Object.keys(rows[0]), ...rows.map(Object.values)].map(r => r.map(cell).join(',')).join('\n')], { type: 'text/csv' })); a.download = name; a.click() }

export default function Accounts({ db, me, branches }) {
  const t = me.tenant_id, owner = me.role === 'owner', key = useRef()
  const [from, setFrom] = useState(today().slice(0, 8) + '01'), [to, setTo] = useState(today()), [branch, setBranch] = useState('')
  const [rows, setRows] = useState([]), [accounts, setAccounts] = useState([]), [ledger, setLedger] = useState(), [ageing, setAgeing] = useState([]), [pending, setPending] = useState([]), [msg, setMsg] = useState('')
  const [payables, setPayables] = useState([]), [suppliers, setSuppliers] = useState([]), [statement, setStatement] = useState(), rec = useRef()
  useEffect(() => { if (!owner) return
    db.rpc('payables_ageing', { p_tenant: t }).then(x => setPayables(x.data ?? []))
    db.from('suppliers').select('id,name').order('name').then(x => setSuppliers(x.data ?? [])) }, [])
  async function show(id) {
    if (!id) return setStatement()
    const [s, i] = await Promise.all([db.rpc('supplier_statement', { p_supplier: id }), db.from('supplier_invoices').select('number,day,due,amount').eq('supplier_id', id).order('day')])
    s.error || i.error ? setMsg((s.error || i.error).message) : setStatement({ entries: s.data, invoices: i.data })
  }
  const range = { p_tenant: t, p_from: from, p_to: to, p_branch: branch || null }
  async function load() {
    setLedger()
    setAccounts((await db.from('accounts').select('code,name').order('code')).data ?? [])
    if (!owner) return
    const b = await db.rpc('books', range)
    if (b.error) return setMsg(b.error.message)
    setRows(b.data); setAgeing((await db.rpc('debt_ageing', { p_tenant: t })).data ?? [])
    setPending((await db.from('journals').select('id,day,memo,debit,credit,amount').eq('status', 'pending')).data ?? [])
  }
  useEffect(() => { if (from && to) load() }, [from, to, branch])
  const run = async (query, done) => { const r = await query; setMsg(r.error ? r.error.message : done(r.data)); if (!r.error) load(); return !r.error }
  const pick = (first, k) => rows.filter(r => r.code.startsWith(first)).reduce((s, r) => s + Number(r[k]), 0)
  const at = code => Number(rows.find(r => r.code === code)?.balance ?? 0)
  const income = -pick('4', 'period'), cogs = at('5000') && Number(rows.find(r => r.code === '5000').period), losses = Number(rows.find(r => r.code === '5100')?.period ?? 0), spent = pick('6', 'period')
  const earned = -(pick('4', 'balance') + pick('5', 'balance') + pick('6', 'balance'))
  const moved = codes => -rows.filter(r => codes.includes(r.code)).reduce((s, r) => s + Number(r.period), 0)
  const cashCodes = ['1000', '1010', '1020'], closing = cashCodes.reduce((s, c) => s + at(c), 0), change = -moved(cashCodes)
  const flow = [['Profit for the period', -(pick('4', 'period') + pick('5', 'period') + pick('6', 'period'))],
    ['Customer debts and staff advances', moved(['1100', '1150'])], ['Stock', moved(['1200', '1290'])], ['Supplier debts', moved(['2000'])], ['Tax, payroll and statutory balances', moved(['1300', '2100', '2200'])]]
  const operating = flow.reduce((s, x) => s + x[1], 0), investing = moved(['1500']), financing = moved(['2300', '3000', '3100'])
  async function exportTax(kind) {
    const { data, error } = await db.rpc('tax_export', { p_tenant: t, p_kind: kind, p_from: from, p_to: to })
    if (error) return setMsg(error.message)
    data.length ? csv(`${kind}-${from}-to-${to}.csv`, data) : setMsg('Nothing to export for those dates.')
  }
  const lines = list => list.map(([k, v]) => <div className="row" key={k}><span>{k}</span><strong>{Number(v).toFixed(2)}</strong></div>)
  const options = accounts.map(a => <option key={a.code} value={a.code}>{a.code} {a.name}</option>)
  return <>
    <p role="status">{msg}</p>
    <form onChange={() => { key.current = undefined }} onSubmit={async e => { const f = values(e), el = e.target; key.current ??= crypto.randomUUID()
      if (await run(db.rpc('post_journal', { p_key: key.current, p_tenant: t, p_branch: f.branch || null, p_day: f.day, p_memo: f.memo, p_debit: f.debit, p_credit: f.credit, p_amount: f.amount }), s => s === 'pending' ? 'Sent to the owner for approval.' : 'Posted.')) { el.reset(); key.current = undefined } }}>
      <h2>Record money: income, expense, deposit, transfer, write-off, opening balance</h2>
      <label>Money goes to / cost (debit) <select name="debit">{options}</select></label>
      <label>Comes from / income (credit) <select name="credit">{options}</select></label>
      <input name="amount" type="number" min="0.01" step="0.01" placeholder="Amount KSh" required /><input name="day" type="date" defaultValue={today()} required />
      <input name="memo" minLength={3} placeholder="Description" required />
      <select name="branch">{owner && <option value="">Whole business</option>}{branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}</select><button>Save</button>
    </form>
    {owner && <>
      <section><input type="date" value={from} onChange={e => setFrom(e.target.value)} /><input type="date" value={to} onChange={e => setTo(e.target.value)} />
        <select value={branch} onChange={e => setBranch(e.target.value)}><option value="">All branches</option>{branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}</select></section>
      {pending.length > 0 && <section><h2>Awaiting approval</h2>{pending.map(j => <div className="row" key={j.id}><span>{j.day} · {j.memo} · {j.debit} from {j.credit} · {j.amount}</span>
        <span><button onClick={() => run(db.rpc('decide_journal', { p_id: j.id, p_ok: true }), () => 'Approved.')}>Approve</button> <button className="alt" onClick={() => run(db.rpc('decide_journal', { p_id: j.id, p_ok: false }), () => 'Rejected.')}>Reject</button></span></div>)}</section>}
      <section><h2>Dashboard at {to}</h2>{lines([['Cash', at('1000')], ['M-Pesa', at('1010')], ['Bank', at('1020')], ['Customers owe', at('1100')], ['We owe suppliers', -at('2000')], ['Stock value', at('1200')]])}</section>
      <section className="receipt"><h2>Profit and loss, {from} to {to}</h2>
        {lines([['Income', income], ['Cost of goods sold', cogs], ['Gross profit', income - cogs], ['Stock losses', losses], ['Expenses', spent], ['Net profit', income - cogs - losses - spent]])}
        <h2>Balance sheet at {to}</h2>
        {lines([['Assets', pick('1', 'balance')], ['Liabilities', -pick('2', 'balance')], ['Owner equity', -pick('3', 'balance')], ['Profit to date', earned]])}
        <button onClick={() => window.print()}>Print</button></section>
      <section className="receipt"><h2>Cash flow, {from} to {to}</h2>
        {lines([['Opening cash, M-Pesa and bank', closing - change], ...flow, ['Net cash from operations', operating], ['Equipment and other fixed assets', investing], ['Loans, owner money and opening balances', financing], ['Closing cash, M-Pesa and bank', closing]])}
        <button onClick={() => window.print()}>Print</button></section>
      <section><h2>Tax schedules, {from} to {to} (all branches)</h2>
        {[['sales', 'VAT sales'], ['returns', 'VAT returns and credits'], ['purchases', 'Supplier invoices'], ['payroll', 'Payroll and statutory']].map(([k, l]) => <button key={k} onClick={() => exportTax(k)}>{l} CSV</button>)}
      </section>
      <section><h2>Trial balance (tap for the general ledger)</h2>
        {rows.map(r => <button className="alt row" key={r.code} onClick={async () => { const g = await db.rpc('general_ledger', { p_tenant: t, p_code: r.code, p_from: from, p_to: to, p_branch: branch || null }); g.error ? setMsg(g.error.message) : setLedger({ r, data: g.data }) }}>
          <span>{r.code} {r.name}</span><span>{r.balance > 0 ? `Dr ${r.balance}` : `Cr ${-r.balance}`}</span></button>)}
        <button onClick={() => csv('trial-balance.csv', rows)}>Export CSV</button></section>
      {ledger && <section><h2>{ledger.r.name}</h2>{ledger.data.map((g, i) => <div className="row" key={i}><span>{g.day} {g.memo}</span><span>{g.amount}</span></div>)}
        <button onClick={() => csv(`ledger-${ledger.r.code}.csv`, ledger.data)}>Export CSV</button></section>}
      <section><h2>Customer debt ageing (today, all branches)</h2>{ageing.map(a => <div className="row" key={a.customer}><span>{a.customer}</span><span>0–30: {a.d30} · 31–60: {a.d60} · 61–90: {a.d90} · 90+: {a.older}</span></div>)}</section>
      <section><h2>Supplier debt ageing (today)</h2>{payables.map(a => <div className="row" key={a.supplier}><span>{a.supplier}</span><span>0–30: {a.d30} · 31–60: {a.d60} · 61–90: {a.d90} · 90+: {a.older}</span></div>)}</section>
      <section><h2>Supplier statement</h2><select defaultValue="" onChange={e => show(e.target.value)}><option value="">Choose a supplier</option>{suppliers.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select>
        {statement?.entries.map((x, i) => <div className="row" key={i}><span>{x.day} {x.what}</span><span>{x.amount}</span></div>)}
        {statement?.invoices.map(x => <div className="row" key={x.number}><span>Invoice {x.number}, {x.day}, due {x.due}</span><span>{x.amount}</span></div>)}
        {statement && <button onClick={() => csv('supplier-statement.csv', statement.entries)}>Export CSV</button>}</section>
      <form onChange={() => { rec.current = undefined }} onSubmit={e => { const f = values(e); rec.current ??= crypto.randomUUID()
        run(db.rpc('reconcile', { p_key: rec.current, p_tenant: t, p_account: f.account, p_day: f.day, p_statement: f.statement }), d => d == 0 ? 'Reconciled: the books agree.' : `Difference of KSh ${d} (statement minus books). Check the ledger.`) }}>
        <h2>Reconcile with a statement</h2><select name="account"><option value="1020">Bank</option><option value="1010">M-Pesa</option><option value="1000">Cash</option></select>
        <input name="day" type="date" defaultValue={today()} required /><input name="statement" type="number" step="0.01" placeholder="Closing balance on statement" required /><button>Compare</button>
      </form>
      <form onSubmit={e => { const f = values(e); run(db.rpc('close_period', { p_tenant: t, p_to: f.to }), () => 'Period closed.') }}><h2>Close books up to</h2><input name="to" type="date" required /><button>Close period</button></form>
    </>}
  </>
}
