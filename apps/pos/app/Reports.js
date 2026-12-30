'use client'
import { useEffect, useState } from 'react'

export default function Reports({ db, branch, products, me }) {
  const [day, setDay] = useState(new Date().toLocaleDateString('en-CA', { timeZone: 'Africa/Nairobi' })), [r, setR] = useState(), [msg, setMsg] = useState('')
  const load = () => db.rpc('daily_report', { p_branch: branch, p_day: day }).then(x => x.error ? setMsg(x.error.message) : setR(x.data))
  useEffect(() => { setR(); if (day) load() }, [branch, day])
  const [profit, setProfit] = useState(), [log, setLog] = useState([])
  useEffect(() => { setProfit(); if (day) db.rpc('profit_report', { p_branch: branch, p_day: day }).then(x => setProfit(x.data)) }, [branch, day])
  const history = () => db.from('audit_log').select('id,at,actor,area,action,before,after').order('id', { ascending: false }).limit(30).then(x => x.error ? setMsg(x.error.message) : setLog(x.data))
  const [flags, setFlags] = useState([])
  const loadFlags = () => db.from('offline_flags').select('id,detail,sale_id').eq('branch_id', branch).is('resolved_at', null).then(x => setFlags(x.data ?? []))
  useEffect(() => { loadFlags() }, [branch])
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
      {profit && <><div className="row"><span>Cost of goods sold</span><strong>{profit.cost}</strong></div>
        <div className="row"><span>Gross profit before returns and expenses</span><strong>{profit.profit}</strong></div>
        {profit.uncosted > 0 && <small>{profit.uncosted} sale line(s) have no cost and are left out of profit.</small>}</>}
      <button onClick={() => window.print()}>Print</button>
    </section>
    {flags.length > 0 && <section><h2>Offline sales to check</h2>
      {flags.map(f => <div className="row" key={f.id}><span>{f.sale_id.slice(0, 8).toUpperCase()} · {f.detail}</span>
        <button onClick={async () => { const { error } = await db.from('offline_flags').update({ resolved_at: new Date().toISOString() }).eq('id', f.id); error ? setMsg(error.message) : loadFlags() }}>Checked</button></div>)}
    </section>}
    <section><h2>Low stock</h2>
      {r?.low.length === 0 && <span>Nothing at or below its reorder level.</span>}
      {r?.low.map((l, i) => <div className="row" key={i}><span>{l.name}</span><span>{l.on_hand} left (reorder at {l.level})</span></div>)}
    </section>
    <form onSubmit={async e => { e.preventDefault(); const f = Object.fromEntries(new FormData(e.target))
      const { error } = await db.from('product_costs').upsert({ tenant_id: me.tenant_id, product_id: f.product, cost: f.cost }); setMsg(error ? error.message : 'Cost saved for future sales.') }}>
      <h2>Set cost of opening stock</h2><select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.base_unit})</option>)}</select>
      <input name="cost" type="number" min="0" step="0.0001" placeholder="Cost per base unit" required /><button>Save</button>
    </form>
    {me.role === 'owner' && <section><h2>Audit log</h2><button onClick={history}>Show latest changes</button>
      {log.map(x => <details className="wide" key={x.id}><summary>{new Date(x.at).toLocaleString('en-KE')} · {x.area} {x.action} · {x.actor?.slice(0, 8) ?? 'system'}</summary>
        <pre style={{ whiteSpace: 'pre-wrap' }}>{JSON.stringify({ before: x.before, after: x.after }, null, 1)}</pre></details>)}
    </section>}
    <form onSubmit={level}><h2>Set reorder level</h2>
      <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.base_unit})</option>)}</select>
      <input name="level" type="number" min="0" step="any" placeholder="Level" required /><button>Save</button>
    </form>
  </>
}
