'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export default function Deliveries({ db, me, branch }) {
  const [list, setList] = useState([]), [sales, setSales] = useState([]), [drivers, setDrivers] = useState([])
  const [msg, setMsg] = useState(''), key = useRef(), driver = me.role === 'driver', planner = ['owner', 'manager', 'cashier'].includes(me.role)
  async function load() {
    const d = await db.from('deliveries').select('*').eq('branch_id', branch).neq('status', 'delivered').order('due')
    if (d.error) return setMsg(d.error.message)
    setList(d.data)
    if (driver) return
    setDrivers((await db.rpc('drivers', { p_branch: branch })).data ?? [])
    setSales((await db.from('sales').select('id,total,created_at,customers(name)').eq('branch_id', branch).order('created_at', { ascending: false }).limit(30)).data ?? [])
  }
  useEffect(() => { setList([]); load() }, [branch])
  async function run(query, done, el) {
    const { error } = await query
    setMsg(error ? error.message : done)
    if (!error) { el?.reset(); key.current = undefined; load() }
  }
  const move = (id, status, extra) => run(db.rpc('update_delivery', { p_id: id, p_status: status, ...extra }), 'Updated.')
  return <>
    <p role="status">{msg}</p>
    {planner && <form onSubmit={e => { const f = values(e); key.current ??= crypto.randomUUID()
      run(db.rpc('schedule_delivery', { p_key: key.current, p_sale: f.sale, p_address: f.address, p_phone: f.phone, p_due: f.due, p_driver: f.driver || null }), 'Delivery scheduled.', e.target) }}>
      <h2>Schedule or reschedule</h2>
      <select name="sale">{sales.map(s => <option key={s.id} value={s.id}>{s.id.slice(0, 8).toUpperCase()} · KSh {s.total} {s.customers?.name}</option>)}</select>
      <input name="address" placeholder="Delivery address" minLength={3} maxLength={200} required /><input name="phone" placeholder="Contact phone" required />
      <input name="due" type="date" required aria-label="Delivery date" />
      <select name="driver"><option value="">Driver not yet chosen</option>{drivers.map(d => <option key={d.id} value={d.id}>{d.email}</option>)}</select>
      <button disabled={!sales.length}>Save</button>
    </form>}
    <section><h2>Open deliveries</h2><button className="alt" onClick={load}>Refresh</button>
      {list.map(d => <div className="wide" key={d.id}>
        <p><strong>{d.due} · {d.status}</strong><br />{d.address} · <a href={'tel:' + d.phone}>{d.phone}</a><br />
          {d.items.map(i => `${i.qty} ${i.unit} ${i.name}`).join(', ')}{d.note && <><br />Note: {d.note}</>}</p>
        {d.status === 'scheduled' && <button onClick={() => move(d.id, 'dispatched')}>Mark dispatched</button>}
        {d.status === 'dispatched' && <form onSubmit={e => { const f = values(e), ok = e.nativeEvent.submitter.value === 'ok'
          move(d.id, ok ? 'delivered' : 'failed', { p_recipient: f.recipient || null, p_note: f.note || null }) }}>
          <input name="recipient" placeholder="Received by" /><input name="note" placeholder="Note, or why it failed" />
          <button value="ok">Delivered</button><button value="no" className="alt">Failed</button></form>}
      </div>)}
    </section>
  </>
}
