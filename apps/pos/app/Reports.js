'use client'
import { useEffect, useState } from 'react'

export default function Reports({ db, branch, products }) {
  const [day, setDay] = useState(new Date().toLocaleDateString('en-CA', { timeZone: 'Africa/Nairobi' })), [r, setR] = useState(), [msg, setMsg] = useState('')
  const load = () => db.rpc('daily_report', { p_branch: branch, p_day: day }).then(x => x.error ? setMsg(x.error.message) : setR(x.data))
  useEffect(() => { setR(); if (day) load() }, [branch, day])
  async function level(e) {
    e.preventDefault()
    const f = Object.fromEntries(new FormData(e.target))
    const { error } = await db.from('products').update({ reorder_level: f.level }).eq('id', f.product)
    setMsg(error ? error.message : 'Reorder level saved.'); load()
  }
  return <>
    <p role="status">{msg}</p>
    <section className="receipt"><h2>Daily report</h2><input type="date" value={day} onChange={e => setDay(e.target.value)} />
      {r && [['Sales made', r.sales_count], ['Sales value', r.sales], ['VAT included', r.vat], ['Returns', r.returns], ['Cash received', r.cash], ['M-Pesa received', r.mpesa], ['Expenses', r.expenses]]
        .map(([k, v]) => <div className="row" key={k}><span>{k}</span><strong>{v}</strong></div>)}
      <button onClick={() => window.print()}>Print</button>
    </section>
    <section><h2>Low stock</h2>
      {r?.low.length === 0 && <span>Nothing at or below its reorder level.</span>}
      {r?.low.map((l, i) => <div className="row" key={i}><span>{l.name}</span><span>{l.on_hand} left (reorder at {l.level})</span></div>)}
    </section>
    <form onSubmit={level}><h2>Set reorder level</h2>
      <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.base_unit})</option>)}</select>
      <input name="level" type="number" min="0" step="any" placeholder="Level" required /><button>Save</button>
    </form>
  </>
}
