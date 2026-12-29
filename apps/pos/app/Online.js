'use client'
import { useEffect, useState } from 'react'

export default function Online({ db, me, branch, onChange }) {
  const [orders, setOrders] = useState([]), [shop, setShop] = useState(), [msg, setMsg] = useState('')
  const load = () => db.from('web_orders').select('*').eq('branch_id', branch).eq('status', 'new').order('created_at').then(r => r.error ? setMsg(r.error.message) : setOrders(r.data))
  useEffect(() => { setOrders([]); load() }, [branch])
  useEffect(() => { db.from('storefronts').select('brand,colour,phone,about,published').maybeSingle().then(r => setShop(r.data ?? {})) }, [])
  async function decide(id, ok) {
    const { error } = await db.rpc('decide_order', { p_order: id, p_accept: ok })
    setMsg(error ? error.message : ok ? 'Accepted: find it under Recent sales.' : 'Rejected.'); load(); onChange()
  }
  async function save(e) {
    e.preventDefault()
    const f = Object.fromEntries(new FormData(e.target))
    const { error } = await db.from('storefronts').upsert({ ...f, tenant_id: me.tenant_id, published: !!f.published })
    setMsg(error ? error.message : 'Shop settings saved.')
  }
  return <>
    <section><h2>Online orders</h2><p role="status">{msg}</p><button onClick={load}>Refresh</button>
      {orders.map(o => <div className="row" key={o.id}>
        <span>{o.name} {o.phone} · {o.fulfilment} {o.address} · {o.lines.map(l => `${l.qty} ${l.unit} ${l.name}`).join(', ')} · KSh {o.total}</span>
        <button onClick={() => decide(o.id, true)}>Accept</button><button className="alt" onClick={() => decide(o.id, false)}>Reject</button>
      </div>)}
    </section>
    {me.role === 'owner' && shop && <form onSubmit={save}><h2>Online shop</h2>
      <input name="brand" defaultValue={shop.brand} placeholder="Shop name" minLength={2} required />
      <input name="colour" type="color" defaultValue={shop.colour ?? '#f2c230'} aria-label="Brand colour" />
      <input name="phone" defaultValue={shop.phone ?? ''} placeholder="Phone" />
      <input name="about" defaultValue={shop.about ?? ''} placeholder="Short description" />
      <label><input name="published" type="checkbox" defaultChecked={shop.published} /> Published</label><button>Save</button>
    </form>}
  </>
}
