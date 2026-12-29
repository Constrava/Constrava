'use client'
import { useEffect, useRef, useState } from 'react'
const url = 'https://nepotixrblmsidelwrzc.supabase.co/rest/v1/rpc/'
const apikey = 'sb_publishable_A-8Yfg3cNFx9JqUkH7zq2Q_wE-oeJMJ' // public by design
async function rpc(fn, body) {
  const r = await fetch(url + fn, { method: 'POST', headers: { apikey, 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  const data = await r.json().catch(() => null)
  if (!r.ok) throw new Error(data?.message ?? 'Something went wrong')
  return data
}

export default function Shop({ slug }) {
  const [shop, setShop] = useState(), [q, setQ] = useState(''), [branch, setBranch] = useState(''), [cart, setCart] = useState({})
  const [msg, setMsg] = useState(''), [cat, setCat] = useState(''), [busy, setBusy] = useState(false), id = useRef(), key = slug ?? (typeof window === 'undefined' ? '' : location.hostname)
  useEffect(() => { rpc('shop_get', { p_key: key }).then(s => { setShop(s); setBranch(s?.branches[0]?.id); if (s) document.title = s.brand }).catch(e => { setShop(null); setMsg(e.message) }) }, [slug])
  if (shop === undefined) return <main>Loading…</main>
  if (!shop) return <main>This shop is not available. {msg}</main>
  const lines = shop.products.filter(p => cart[p.id] > 0)
  const total = lines.reduce((t, p) => t + p.price * cart[p.id], 0)
  const set = (p, n) => { setCart({ ...cart, [p]: n }); id.current = undefined }
  async function order(e) {
    e.preventDefault()
    const f = Object.fromEntries(new FormData(e.target))
    id.current ??= crypto.randomUUID(); setBusy(true); setMsg('')
    try {
      const t = await rpc('place_order', { p_id: id.current, p_shop: key, p_branch: branch, p_name: f.name, p_phone: f.phone.replace(/\s/g, ''), p_fulfilment: f.fulfilment, p_address: f.address || null,
        p_lines: lines.map(p => ({ product_id: p.id, qty: +cart[p.id] })) })
      setMsg(`Order ${id.current.slice(0, 8).toUpperCase()} received, KSh ${t}. The shop will call to confirm. No payment has been taken.`)
      setCart({}); id.current = undefined
    } catch (x) { setMsg(x.message) }
    setBusy(false)
  }
  return <div style={{ '--brand': shop.colour }}>
    <header><h1>{shop.brand}</h1><p>{shop.about}</p>{shop.phone && <a style={{ color: 'inherit' }} href={'tel:' + shop.phone}>{shop.phone}</a>}</header>
    <main>
      <p role="status"><strong>{msg}</strong></p>
      <p><input type="search" placeholder="Search products" value={q} onChange={e => setQ(e.target.value)} />{' '}
        <select aria-label="Category" value={cat} onChange={e => setCat(e.target.value)}><option value="">All categories</option>
          {[...new Set(shop.products.map(p => p.category).filter(Boolean))].sort().map(c => <option key={c}>{c}</option>)}</select>{' '}
        <select value={branch} onChange={e => { setBranch(e.target.value); id.current = undefined }}>{shop.branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}</select></p>
      <div className="grid">{shop.products.filter(p => (!cat || p.category === cat) && p.name.toLowerCase().includes(q.toLowerCase())).map(p => <article key={p.id}>
        {p.image && <img src={'https://nepotixrblmsidelwrzc.supabase.co/storage/v1/object/public/products/' + p.image} alt={p.name} loading="lazy" />}
        <strong>{p.name}</strong><span>KSh {p.price} per {p.unit}</span><small>{p.in.includes(branch) ? 'In stock' : 'Ask about availability'}</small>
        <input type="number" min="0" step="any" aria-label={'Quantity of ' + p.name} placeholder="Quantity" value={cart[p.id] ?? ''} onChange={e => set(p.id, e.target.value)} />
      </article>)}</div>
      {lines.length > 0 && <form onSubmit={order} onChange={() => { id.current = undefined }}>
        <h2>Your order: KSh {total.toFixed(2)}</h2>
        {lines.map(p => <span key={p.id}>{cart[p.id]} {p.unit} × {p.name}</span>)}
        <input name="name" placeholder="Your name" minLength={2} required /><input name="phone" type="tel" placeholder="Phone, e.g. 07…" required />
        <select name="fulfilment"><option value="collect">Collect from branch</option><option value="delivery">Delivery (fee confirmed by phone)</option></select>
        <input name="address" placeholder="Delivery address" maxLength={200} />
        <small>Your details are shared with {shop.brand} to handle this order.</small>
        <button disabled={busy}>Place order</button>
      </form>}
    </main>
  </div>
}
