'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@supabase/supabase-js'
import Sales from './Sales'
import Login from './Login'
import Counter from './Counter'
import Online from './Online'
import Catalogue from './Catalogue'
import Team, { Invites } from './Team'
import Purchasing from './Purchasing'

// The publishable key is designed to be public; row-level security protects the data.
const db = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || 'https://nepotixrblmsidelwrzc.supabase.co',
  process.env.NEXT_PUBLIC_SUPABASE_KEY || 'sb_publishable_A-8Yfg3cNFx9JqUkH7zq2Q_wE-oeJMJ')
const form = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export default function Page() {
  const [user, setUser] = useState(), [branches, setBranches] = useState(), [branch, setBranch] = useState('')
  const [products, setProducts] = useState([]), [cart, setCart] = useState({}), [msg, setMsg] = useState('')
  const [key, setKey] = useState(), [busy, setBusy] = useState(false), [unsure, setUnsure] = useState(false), [me, setMe] = useState()

  useEffect(() => {
    const { data } = db.auth.onAuthStateChange((_, s) => setUser(s?.user ?? null))
    return () => data.subscription.unsubscribe()
  }, [])
  async function loadBranches() {
    const { data, error } = await db.from('branches').select('id,name,tenant_id').order('name')
    if (error) return setMsg(error.message)
    const m = await db.from('memberships').select('tenant_id,role,branch_id').eq('user_id', user.id).maybeSingle()
    if (m.error) return setMsg(m.error.message)
    const mine = data.filter(b => !m.data?.branch_id || b.id === m.data.branch_id)
    setMe(m.data); setBranches(mine); setBranch(b => mine.some(x => x.id === b) ? b : mine[0]?.id ?? '')
  }
  async function loadProducts() {
    const { data, error } = await db.from('products')
      .select('id,sku,name,base_unit,product_prices(unit,price,tier),stock(branch_id,on_hand)').order('name')
    if (error) return setMsg(error.message)
    setProducts(data)
  }
  useEffect(() => { setCart({}); setBranches(undefined); if (user) loadBranches() }, [user?.id])
  useEffect(() => { if (branch) loadProducts() }, [branch])

  async function signIn(e) {
    const f = form(e), up = e.nativeEvent.submitter.value === 'up'
    const { data, error } = await db.auth[up ? 'signUp' : 'signInWithPassword'](f)
    setMsg(error?.message ?? (up && !data.session ? 'Check your email to confirm, then sign in.' : ''))
  }
  async function setup(e) {
    const f = form(e)
    const { error } = await db.rpc('create_business', { p_name: f.name, p_slug: f.slug, p_branch: f.branch })
    error ? setMsg(error.message) : loadBranches()
  }
  async function addProduct(e) {
    const el = e.target, f = form(e), tenant_id = branches.find(b => b.id === branch).tenant_id
    const p = await db.from('products').insert({ tenant_id, sku: f.sku, name: f.name, base_unit: f.unit }).select().single()
    if (p.error) return setMsg(p.error.message)
    let r = await db.from('product_prices').insert({ tenant_id, product_id: p.data.id, unit: f.unit, factor: 1, price: f.price })
    if (!r.error && +f.qty > 0) r = await db.rpc('receive_stock', { p_branch: branch, p_product: p.data.id, p_qty: f.qty })
    setMsg(r.error ? 'Product saved, but: ' + r.error.message : 'Product added.'); el.reset(); loadProducts()
  }
  function change(id, qty) { setCart({ ...cart, [id]: qty }); setKey(undefined) }

  const price = p => p.product_prices.find(x => x.tier === 'retail' && x.unit === p.base_unit)?.price
  const lines = products.filter(p => cart[p.id] !== undefined)
  const total = lines.reduce((s, p) => s + price(p) * cart[p.id], 0)

  async function sell() {
    const k = key ?? crypto.randomUUID(); setKey(k); setBusy(true)
    const { error } = await db.rpc('post_sale', { p_branch: branch, p_key: k,
      p_lines: lines.map(p => ({ product_id: p.id, unit: p.base_unit, qty: +cart[p.id] })) })
    setBusy(false)
    if (!error) { setUnsure(false); setCart({}); setKey(undefined); setMsg('Sale recorded.'); return loadProducts() }
    setUnsure(!error.code)
    setMsg(error.code ? error.message : 'No reply. Press Complete sale again; it will not be recorded twice.')
  }

  if (user === undefined || (user && !branches)) return <main>Loading… {msg}</main>
  if (!user) return <Login onSubmit={signIn} msg={msg} />
  return <main>
    <h1>Constrava POS</h1>
    <p role="status">{msg}</p>
    {!branches.length ? <><Invites db={db} onJoin={loadBranches} /><form onSubmit={setup}>
      <h2>Set up your business</h2>
      <input name="name" placeholder="Business name" required />
      <input name="slug" placeholder="Short web name, e.g. urbanmark" pattern="[a-z0-9\-]{3,40}" required />
      <input name="branch" placeholder="First branch" required />
      <button>Create</button>
    </form></> : <>
      <section>
        <select value={branch} disabled={unsure} onChange={e => { setBranch(e.target.value); setCart({}); setKey(undefined) }}>
          {branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}
        </select>
        <button onClick={() => db.auth.signOut()}>Sign out</button>
      </section>
      <section><h2>Products</h2>
        {products.map(p => <div className="row" key={p.id}>
          <span>{p.name} · KSh {price(p)} per {p.base_unit} · {p.stock.find(s => s.branch_id === branch)?.on_hand ?? 0} in stock</span>
          <button disabled={busy || unsure || price(p) === undefined} onClick={() => change(p.id, +(cart[p.id] ?? 0) + 1)}>Add</button>
        </div>)}
      </section>
      <section><h2>Current sale</h2>
        {lines.map(p => <label className="row" key={p.id}>{p.name}
          <input type="number" min="0.01" step="any" disabled={busy || unsure} value={cart[p.id]} onChange={e => change(p.id, e.target.value)} />
          <button disabled={busy || unsure} onClick={() => { const c = { ...cart }; delete c[p.id]; setCart(c); setKey(undefined) }}>Remove</button>
        </label>)}
        <div className="row"><strong>Total KSh {total.toFixed(2)}</strong>
          <button disabled={busy || !lines.length || lines.some(p => !(cart[p.id] > 0))} onClick={sell}>Complete sale</button></div>
      </section>
      {me && <Counter db={db} me={me} branch={branch} products={products} onChange={loadProducts} />}
      {me && me.role !== 'storekeeper' && <Online db={db} me={me} branch={branch} onChange={loadProducts} />}
      <Sales db={db} role={me?.role} branch={branch} tick={products} />
      {['owner', 'manager', 'storekeeper'].includes(me?.role) && <Team db={db} me={me} branches={branches} branch={branch} products={products} onChange={() => { loadBranches(); loadProducts() }} />}
      {['owner', 'manager', 'storekeeper'].includes(me?.role) && <Purchasing db={db} me={me} branch={branch} products={products} onChange={loadProducts} />}
      {['owner', 'manager'].includes(me?.role) && <Catalogue db={db} me={me} products={products} onChange={loadProducts} />}
      {['owner', 'manager'].includes(me?.role) && <form onSubmit={addProduct}><h2>Add product (owner or manager)</h2>
        <input name="sku" placeholder="SKU" required /><input name="name" placeholder="Name" required />
        <input name="unit" placeholder="Unit, e.g. bag" required />
        <input name="price" type="number" min="0" step="0.01" placeholder="Price KSh" required />
        <input name="qty" type="number" min="0" step="any" placeholder="Opening stock" />
        <button>Save</button>
      </form>}
    </>}
  </main>
}
