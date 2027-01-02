'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export default function Purchasing({ db, me, branch, products, onChange }) {
  const [suppliers, setSuppliers] = useState([]), [orders, setOrders] = useState([]), [owed, setOwed] = useState([])
  const [lines, setLines] = useState([]), [msg, setMsg] = useState(''), [busy, setBusy] = useState(false)
  const keys = useRef({}), key = k => keys.current[k] ??= crypto.randomUUID()
  const buyer = me.role !== 'storekeeper', owner = me.role === 'owner'
  async function load() {
    const [s, o, b] = await Promise.all([
      db.from('suppliers').select('id,name').order('name'),
      db.from('purchase_orders').select('id,created_at,cancelled_at,suppliers(name),po_lines(id,qty,received,unit_cost,products(name))')
        .eq('branch_id', branch).order('created_at', { ascending: false }).limit(20),
      owner ? db.from('supplier_balances').select('id,name,balance') : { data: [] }])
    const error = s.error || o.error || b.error
    if (error) return setMsg(error.message)
    setSuppliers(s.data); setOrders(o.data); setOwed(b.data)
  }
  useEffect(() => { setLines([]); setOrders([]); keys.current = {}; load() }, [branch])
  async function run(name, action, done, el) {
    setBusy(true); const { error } = await action; setBusy(false)
    setMsg(error ? error.message : done)
    if (!error) { delete keys.current[name]; el?.reset(); load(); onChange() }
    return !error
  }
  const reset = k => () => { delete keys.current[k] }

  return <>
    <p role="status">{msg}</p>
    {buyer && <>
      <form onSubmit={e => { const f = values(e); run('s', db.from('suppliers').insert({ tenant_id: me.tenant_id, ...f }), 'Supplier added.', e.target) }}>
        <h2>Add supplier</h2><input name="name" placeholder="Supplier name" required /><input name="phone" placeholder="Phone" /><button disabled={busy}>Add</button>
      </form>
      <form onSubmit={e => { const f = values(e); setLines([...lines, f]); delete keys.current.o; e.target.reset() }}>
        <h2>New purchase order</h2>
        <select name="product_id">{products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.base_unit})</option>)}</select>
        <input name="qty" type="number" min="0.0001" step="any" placeholder="Quantity" required />
        <input name="unit_cost" type="number" min="0" step="0.01" placeholder="Unit cost KSh" required />
        <button disabled={busy}>Add line</button>
        {lines.map((l, i) => <div className="row" key={i}><span>{l.qty} × {products.find(p => p.id === l.product_id)?.name} at {l.unit_cost}</span>
          <button type="button" onClick={() => { setLines(lines.filter((_, j) => j !== i)); delete keys.current.o }}>Remove</button></div>)}
      </form>
      {lines.length > 0 && <form onChange={reset('o')} onSubmit={async e => { const f = values(e)
        if (await run('o', db.rpc('create_order', { p_key: key('o'), p_branch: branch, p_supplier: f.supplier, p_lines: lines }), 'Order saved.')) setLines([]) }}>
        <select name="supplier" required>{suppliers.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select><button disabled={busy || !suppliers.length}>Save order</button>
      </form>}
    </>}
    {buyer && <form onSubmit={e => { const f = values(e); run('i', db.from('supplier_invoices').insert({ tenant_id: me.tenant_id, ...f }), 'Invoice recorded.', e.target) }}>
      <h2>Supplier invoice</h2><select name="supplier_id">{suppliers.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select>
      <input name="number" placeholder="Invoice number" required /><label>Dated <input name="day" type="date" required /></label><label>Due <input name="due" type="date" required /></label>
      <input name="amount" type="number" min="0.01" step="0.01" placeholder="Total incl. VAT KSh" required /><input name="vat" type="number" min="0" step="0.01" placeholder="VAT on invoice" defaultValue="0" required /><input name="supplier_pin" placeholder="Supplier KRA PIN" /><button disabled={busy || !suppliers.length}>Save</button>
    </form>}
    <section><h2>Goods received</h2>
      {orders.filter(o => !o.cancelled_at).flatMap(o => o.po_lines.filter(l => Number(l.received) < Number(l.qty)).map(l =>
        <form className="row" key={l.id} onChange={reset(l.id)} onSubmit={e => { const f = values(e)
          run(l.id, db.rpc('receive_goods', { p_key: key(l.id), p_order: o.id, p_lines: [{ line_id: l.id, qty: f.qty }] }), 'Goods received.', e.target) }}>
          <span>{o.suppliers.name}: {l.products.name}, {l.received} of {l.qty}</span>
          <input name="qty" type="number" min="0.0001" step="any" max={(l.qty - l.received).toFixed(4)} placeholder="Arrived" required /><button disabled={busy}>Receive</button>
        </form>))}
    </section>
    {buyer && <section><h2>Cancel or return</h2>
      {orders.map(o => <div className="wide" key={o.id}>
        <div className="row"><span>{o.suppliers.name}, {new Date(o.created_at).toLocaleDateString('en-KE')}{o.cancelled_at && ' (cancelled)'}</span>
          {!o.cancelled_at && o.po_lines.some(l => Number(l.received) < Number(l.qty)) && <button className="alt" disabled={busy} onClick={() => run('x', db.rpc('cancel_order', { p_order: o.id }), 'Outstanding items cancelled.')}>Cancel outstanding</button>}</div>
        {o.po_lines.filter(l => l.received > 0).map(l => <form className="row" key={l.id} onChange={reset('r' + l.id)} onSubmit={e => { const f = values(e)
          run('r' + l.id, db.rpc('return_to_supplier', { p_key: key('r' + l.id), p_line: l.id, p_qty: f.qty, p_reason: f.reason }), 'Returned to supplier.', e.target) }}>
          <span>{l.products.name}, {l.received} received</span><input name="qty" type="number" min="0.0001" step="any" placeholder="Send back" required /><input name="reason" minLength={3} placeholder="Reason" required /><button disabled={busy}>Return</button>
        </form>)}
      </div>)}
    </section>}
    {owner && <section><h2>Owed to suppliers</h2>
      {owed.map(s => <form className="row" key={s.id} onChange={reset(s.id)} onSubmit={e => { const f = values(e)
        run(s.id, db.rpc('pay_supplier', { p_key: key(s.id), p_supplier: s.id, p_amount: f.amount, p_from: f.from }), 'Payment recorded.', e.target) }}>
        <span>{s.name}: KSh {s.balance}</span>
        {s.balance > 0 && <><input name="amount" type="number" min="0.01" step="0.01" max={s.balance} placeholder="Paid" required /><select name="from"><option value="1020">from bank</option><option value="1010">from M-Pesa</option><option value="1000">from cash</option></select><button disabled={busy}>Record payment</button></>}
      </form>)}
    </section>}
  </>
}
