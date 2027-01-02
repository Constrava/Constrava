'use client'
import { useEffect, useRef, useState } from 'react'
import { enqueue } from './offline'
import MpesaPrompt from './MpesaPrompt'

export default function Till({ db, me, branch, products, onSold, onLock }) {
  const [q, setQ] = useState(''), [tier, setTier] = useState('retail'), [cart, setCart] = useState([])
  const [method, setMethod] = useState('cash'), [given, setGiven] = useState(''), [ref, setRef] = useState('')
  const [msg, setMsg] = useState(''), [busy, setBusy] = useState(false), [unsure, setUnsure] = useState(false), key = useRef()
  const [customers, setCustomers] = useState([]), [customer, setCustomer] = useState('')
  const loadCustomers = () => db.from('customer_balances').select('id,name,balance,credit_limit').order('name').then(r => r.data && setCustomers(r.data))
  useEffect(() => { loadCustomers() }, [products])
  const locked = busy || unsure, fresh = () => { key.current = undefined }
  const prices = p => p.product_prices.filter(x => x.tier === tier)
  const lines = cart.map(c => { const p = products.find(x => x.id === c.id), r = p && prices(p).find(x => x.unit === c.unit); return { ...c, p, price: r?.price } }).filter(l => l.p)
  const total = lines.reduce((t, l) => t + Math.round(l.price * l.qty * 100) / 100, 0)
  const found = products.filter(p => prices(p).length && `${p.name} ${p.sku} ${p.barcode ?? ''}`.toLowerCase().includes(q.toLowerCase())).slice(0, 12)
  function add(p) {
    if (locked) return
    const unit = (prices(p).find(x => x.unit === p.base_unit) ?? prices(p)[0]).unit, i = cart.findIndex(c => c.id === p.id && c.unit === unit)
    setCart(i < 0 ? [...cart, { id: p.id, unit, qty: 1 }] : cart.map((c, j) => j === i ? { ...c, qty: +c.qty + 1 } : c)); setQ(''); fresh()
  }
  function scan(e) {
    if (e.key !== 'Enter') return
    const p = products.find(p => p.barcode === q.trim() || p.sku.toLowerCase() === q.trim().toLowerCase()) ?? (found.length === 1 ? found[0] : null)
    p && prices(p).length ? add(p) : setMsg('No single product matches.')
  }
  const edit = (i, v) => { setCart(cart.map((c, j) => j === i ? { ...c, ...v } : c)); fresh() }
  async function pay() {
    key.current ??= crypto.randomUUID(); setBusy(true)
    const credit = method === 'credit'
    const { data, error } = await db.rpc('checkout', { p_key: key.current, p_branch: branch, p_tier: tier,
      p_lines: lines.map(l => ({ product_id: l.id, unit: l.unit, qty: +l.qty })), p_method: credit ? null : method,
      p_amount: credit ? null : method === 'cash' && given ? +given : total, p_reference: method === 'mpesa_manual' ? ref : null, p_customer: customer || null })
    setBusy(false)
    if (error && !error.code && method === 'cash' && tier === 'retail' && !customer && (given === '' || +given >= total)) {
      try {
        enqueue({ key: key.current, user: me.user_id, branch, total: total.toFixed(2), at: new Date().toISOString(), lines: lines.map(l => ({ product_id: l.id, unit: l.unit, qty: +l.qty, price: l.price })) })
        setMsg(`Saved offline: KSh ${total.toFixed(2)}${+given > total ? `, change ${(given - total).toFixed(2)}` : ''}. Ref ${key.current.slice(0, 8).toUpperCase()}. It will send automatically.`)
        setCart([]); setGiven(''); setUnsure(false); onLock(false); return fresh()
      } catch { setMsg('This device could not save the sale.') }
    }
    setUnsure(!!error && !error.code); onLock(!!error && !error.code)
    if (error) return setMsg(error.code ? error.message : 'No reply. Press Complete again; it will not be recorded twice.')
    setMsg(method === 'cash' && +given > total ? `Sale done. Change KSh ${(given - total).toFixed(2)}` : 'Sale done.')
    setCart([]); setCustomer(''); setGiven(''); setRef(''); fresh(); onSold(data)
  }
  const [quotes, setQuotes] = useState([]), [who, setWho] = useState(''), [shown, setShown] = useState(), quoteKey = useRef()
  const loadQuotes = () => db.from('quotes').select('*').eq('branch_id', branch).order('created_at', { ascending: false }).limit(8).then(r => setQuotes(r.data ?? []))
  useEffect(() => { loadQuotes() }, [])
  useEffect(() => { quoteKey.current = undefined }, [cart, who, tier])
  async function quote() {
    quoteKey.current ??= crypto.randomUUID()
    const { error } = await db.rpc('save_quote', { p_key: quoteKey.current, p_branch: branch, p_customer: who, p_tier: tier, p_lines: lines.map(l => ({ product_id: l.id, unit: l.unit, qty: +l.qty })) })
    setMsg(error ? error.message : 'Quotation saved below.'); if (!error) loadQuotes()
  }
  function use(x) { setTier(x.tier); setCart(x.lines.map(l => ({ id: l.product_id, unit: l.unit, qty: l.qty }))); fresh(); setMsg('Quotation loaded at today’s prices. Check the total.') }
  const short = method === 'cash' && given !== '' && +given < total

  return <div className="till">
    <section>
      <input autoFocus className="wide" placeholder="Scan barcode or search" value={q} onChange={e => setQ(e.target.value)} onKeyDown={scan} />
      {me.role !== 'cashier' && <select value={tier} disabled={locked} onChange={e => { setTier(e.target.value); setCart([]); fresh() }}>
        {['retail', 'wholesale', 'bulk', 'contractor'].map(t => <option key={t}>{t}</option>)}</select>}
      {found.map(p => <button key={p.id} className="alt row" disabled={locked} onClick={() => add(p)}>
        <span>{p.name}</span><span>{p.stock.find(s => s.branch_id === branch)?.on_hand ?? 0} {p.base_unit}</span></button>)}
    </section>
    <section><h2>Current sale</h2><p role="status">{msg}</p>
      {lines.map((l, i) => <div className="row" key={l.id + l.unit}><span>{l.p.name}</span>
        <input type="number" min="0.01" step="any" value={l.qty} disabled={locked} onChange={e => edit(i, { qty: e.target.value })} />
        <select value={l.unit} disabled={locked} onChange={e => edit(i, { unit: e.target.value })}>{prices(l.p).map(x => <option key={x.unit} value={x.unit}>{x.unit} @ {x.price}</option>)}</select>
        <button className="alt" aria-label="Remove" disabled={locked} onClick={() => { setCart(cart.filter((_, j) => j !== i)); fresh() }}>×</button></div>)}
      <h1>KSh {total.toFixed(2)}</h1>
      <select aria-label="Customer" value={customer} disabled={locked} onFocus={loadCustomers} onChange={e => { setCustomer(e.target.value); fresh() }}>
        <option value="">Walk-in customer</option>{customers.map(c => <option key={c.id} value={c.id}>{c.name} (owes {c.balance} of {c.credit_limit})</option>)}</select>
      <select value={method} disabled={locked} onChange={e => { setMethod(e.target.value); fresh() }}><option value="cash">Cash</option><option value="mpesa_manual">M-Pesa (manual)</option><option value="credit">Pay later</option></select>
      {method === 'cash' && <input type="number" min="0" step="0.01" placeholder="Cash given" value={given} disabled={locked} onChange={e => { setGiven(e.target.value); fresh() }} />}
      {method === 'mpesa_manual' && <MpesaPrompt db={db} branch={branch} amount={total} onPaid={c => { setRef(c); fresh() }} />}
      {method === 'mpesa_manual' && <input placeholder="M-Pesa code" value={ref} disabled={locked} onChange={e => { setRef(e.target.value); fresh() }} />}
      {short && <small>Part payment: the rest stays as a balance.</small>}
      <button className="wide" disabled={busy || !lines.length || lines.some(l => !(l.qty > 0) || l.price === undefined) || (method === 'cash' && given !== '' && !(+given > 0))} onClick={pay}>Complete sale</button>
      <input placeholder="Name on quotation" value={who} onChange={e => setWho(e.target.value)} />
      <button className="alt" disabled={locked || !lines.length || lines.some(l => !(l.qty > 0))} onClick={quote}>Save as quotation</button>
    </section>
    <section><h2>Recent quotations</h2>
      {quotes.map(x => <div className="row" key={x.id}><span>{x.customer} · KSh {x.total}</span><span>
        <button className="alt" onClick={() => setShown(x)}>View</button> <button className="alt" disabled={locked || (me.role === 'cashier' && x.tier !== 'retail')} onClick={() => use(x)}>Load</button></span></div>)}
    </section>
    {shown && <section className="receipt"><h2>Quotation {shown.id.slice(0, 8).toUpperCase()} for {shown.customer}</h2>
      <div className="row"><span>Date: {new Date(shown.created_at).toLocaleDateString('en-KE')}</span></div>
      {shown.lines.map((l, i) => <div className="row" key={i}><span>{l.qty} {l.unit} {l.name} @ {l.price}</span><span>{(l.qty * l.price).toFixed(2)}</span></div>)}
      <div className="row"><strong>Total</strong><strong>KSh {shown.total}</strong></div><button onClick={() => window.print()}>Print</button>
    </section>}
  </div>
}
