'use client'
import { useEffect, useRef, useState } from 'react'

export default function Sales({ db, branch, tick, role, openId }) {
  const [sales, setSales] = useState([]), [open, setOpen] = useState(), [msg, setMsg] = useState(''), [busy, setBusy] = useState(false)
  const key = useRef()
  async function load() {
    const { data, error } = await db.from('sales')
      .select('id,total,created_at,sale_lines(id,qty,unit,line_total,vat_amount,products(name)),payments(id,method,amount,reference,verified),returns(id,line_id,qty,value,refund,method)')
      .eq('branch_id', branch).order('created_at', { ascending: false }).limit(10)
    error ? setMsg(error.message) : setSales(data)
  }
  useEffect(() => { setSales([]); setOpen(); load() }, [branch, tick])
  const [biz, setBiz] = useState()
  useEffect(() => { db.from('business_settings').select('*').maybeSingle().then(r => setBiz(r.data)) }, [])
  useEffect(() => { if (openId) setOpen(openId) }, [openId, tick])
  const sum = (a, k) => a.reduce((t, x) => t + Number(x[k]), 0)
  const paid = s => sum(s.payments, 'amount') + sum(s.returns, 'value') - sum(s.returns, 'refund')
  const sale = sales.find(s => s.id === open)

  async function pay(e) {
    e.preventDefault()
    const el = e.target, f = Object.fromEntries(new FormData(el))
    key.current ??= crypto.randomUUID(); setBusy(true)
    const { error } = await db.rpc('record_payment', { p_sale: sale.id, p_key: key.current,
      p_method: f.method, p_amount: f.amount, p_reference: f.method === 'cash' ? null : f.reference })
    setBusy(false)
    setMsg(error ? error.message : 'Payment recorded.')
    if (!error) { key.current = undefined; el.reset(); load() }
  }

  const back = useRef()
  async function giveBack(e) {
    e.preventDefault()
    const el = e.target, f = Object.fromEntries(new FormData(el))
    back.current ??= crypto.randomUUID(); setBusy(true)
    const { error } = await db.rpc('process_return', { p_key: back.current, p_line: f.line, p_qty: f.qty, p_method: f.method, p_reason: f.reason, p_restock: !!f.restock })
    setBusy(false); setMsg(error ? error.message : 'Return recorded. Check the receipt for any refund due.')
    if (!error) { back.current = undefined; el.reset(); load() }
  }

  return <>
    <section><h2>Recent sales</h2><p role="status">{msg}</p>
      {sales.map(s => <div className="row" key={s.id}>
        <span>{new Date(s.created_at).toLocaleString('en-KE')} · KSh {s.total} · balance {(s.total - paid(s)).toFixed(2)}</span>
        <button onClick={() => { setOpen(s.id); key.current = undefined; setMsg('') }}>Open</button>
      </div>)}
    </section>
    {sale && <section className="receipt"><h2>Receipt {sale.id.slice(0, 8).toUpperCase()}</h2>
      {biz && <div className="row"><span>{[biz.legal_name, biz.address, biz.phone, biz.tax_pin && 'PIN ' + biz.tax_pin].filter(Boolean).join(' · ')}</span></div>}
      {sale.sale_lines.map(l => <div className="row" key={l.id}><span>{l.qty} {l.unit} {l.products.name}</span><span>{l.line_total}</span></div>)}
      <div className="row"><strong>Total</strong><strong>KSh {sale.total}</strong></div>
      {sum(sale.sale_lines, 'vat_amount') > 0 && <div className="row"><span>Includes VAT</span><span>{sum(sale.sale_lines, 'vat_amount').toFixed(2)}</span></div>}
      {biz?.footer && <div className="row"><span>{biz.footer}</span></div>}
      {sale.payments.map(p => <div className="row" key={p.id}><span>{p.method === 'write_off' ? 'Written off' : p.method === 'cash' ? 'Cash' : (p.verified ? 'M-Pesa (confirmed) ' : 'M-Pesa (entered by staff) ') + p.reference}</span><span>{p.amount}</span></div>)}
      <div className="row"><span>Balance</span><span>KSh {(sale.total - paid(sale)).toFixed(2)}</span></div>
      {sale.returns.map(r => <div className="row" key={r.id}><span>Returned {r.qty} · refunded {r.refund} {r.method === 'cash' ? 'cash' : 'M-Pesa'}</span><span>−{r.value}</span></div>)}
      {['owner', 'manager'].includes(role) && <form onSubmit={giveBack} onChange={() => { back.current = undefined }}>
        <select name="line">{sale.sale_lines.map(l => <option key={l.id} value={l.id}>{l.products.name}</option>)}</select>
        <input name="qty" type="number" min="0.0001" step="any" placeholder="Qty returned" required />
        <input name="reason" minLength={3} placeholder="Reason" required />
        <select name="method"><option value="cash">Refund in cash</option><option value="mpesa_manual">Refund by M-Pesa</option></select>
        <label><input name="restock" type="checkbox" /> Back into stock</label><button disabled={busy}>Record return</button>
      </form>}
      {sale.total - paid(sale) > 0 && <form onSubmit={pay} onChange={() => { key.current = undefined }}>
        <select name="method"><option value="cash">Cash</option><option value="mpesa_manual">M-Pesa (manual)</option></select>
        <input name="amount" type="number" min="0.01" step="0.01" max={(sale.total - paid(sale)).toFixed(2)} placeholder="Amount" required />
        <input name="reference" placeholder="M-Pesa code" />
        <button disabled={busy}>Record payment</button>
      </form>}
      <button onClick={() => window.print()}>Print</button>
    </section>}
  </>
}
