'use client'
import { useEffect, useRef, useState } from 'react'

export default function Sales({ db, branch, tick }) {
  const [sales, setSales] = useState([]), [open, setOpen] = useState(), [msg, setMsg] = useState(''), [busy, setBusy] = useState(false)
  const key = useRef()
  async function load() {
    const { data, error } = await db.from('sales')
      .select('id,total,created_at,sale_lines(id,qty,unit,line_total,products(name)),payments(id,method,amount,reference)')
      .eq('branch_id', branch).order('created_at', { ascending: false }).limit(10)
    error ? setMsg(error.message) : setSales(data)
  }
  useEffect(() => { setSales([]); setOpen(); load() }, [branch, tick])
  const paid = s => s.payments.reduce((a, p) => a + Number(p.amount), 0)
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

  return <>
    <section><h2>Recent sales</h2><p role="status">{msg}</p>
      {sales.map(s => <div className="row" key={s.id}>
        <span>{new Date(s.created_at).toLocaleString('en-KE')} · KSh {s.total} · balance {(s.total - paid(s)).toFixed(2)}</span>
        <button onClick={() => { setOpen(s.id); key.current = undefined; setMsg('') }}>Open</button>
      </div>)}
    </section>
    {sale && <section className="receipt"><h2>Receipt {sale.id.slice(0, 8).toUpperCase()}</h2>
      {sale.sale_lines.map(l => <div className="row" key={l.id}><span>{l.qty} {l.unit} {l.products.name}</span><span>{l.line_total}</span></div>)}
      <div className="row"><strong>Total</strong><strong>KSh {sale.total}</strong></div>
      {sale.payments.map(p => <div className="row" key={p.id}><span>{p.method === 'cash' ? 'Cash' : 'M-Pesa (entered by staff) ' + p.reference}</span><span>{p.amount}</span></div>)}
      <div className="row"><span>Balance</span><span>KSh {(sale.total - paid(sale)).toFixed(2)}</span></div>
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
