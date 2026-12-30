'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@supabase/supabase-js'
import Sales from './Sales'
import Till from './Till'
import Payroll from './Payroll'
import Accounts from './Accounts'
import Offline, { recall, remember } from './offline'
import Deliveries from './Deliveries'
import Reports from './Reports'
import Customers from './Customers'
import { Settings, Units } from './Setup'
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
  const [products, setProducts] = useState([]), [msg, setMsg] = useState(''), [me, setMe] = useState()
  const [tab, setTab] = useState('Till'), [sold, setSold] = useState(), [locked, setLocked] = useState(false)

  useEffect(() => {
    const { data } = db.auth.onAuthStateChange((_, s) => setUser(s?.user ?? null))
    return () => data.subscription.unsubscribe()
  }, [])
  async function loadBranches() {
    const { data, error } = await db.from('branches').select('id,name,tenant_id').order('name')
    if (error) {
      const saved = !error.code && recall('shop-' + user.id)
      if (!saved) return setMsg(error.message)
      setMe(saved.me); setBranches(saved.branches); setBranch(saved.branches[0]?.id ?? ''); return setMsg('Offline: using saved data.')
    }
    const m = await db.from('memberships').select('tenant_id,role,branch_id,user_id').eq('user_id', user.id).maybeSingle()
    if (m.error) return setMsg(m.error.message)
    const mine = data.filter(b => !m.data?.branch_id || b.id === m.data.branch_id)
    remember('shop-' + user.id, { me: m.data, branches: mine })
    setMe(m.data); setBranches(mine); setBranch(b => mine.some(x => x.id === b) ? b : mine[0]?.id ?? '')
  }
  async function loadProducts() {
    const { data, error } = await db.from('products')
      .select('id,sku,name,base_unit,barcode,product_prices(unit,price,tier),stock(branch_id,on_hand)').order('name')
    if (error) { const saved = !error.code && recall('products-' + user.id); return saved ? setProducts(saved) : setMsg(error.message) }
    remember('products-' + user.id, data); setProducts(data)
  }
  useEffect(() => { setMe(); setBranches(undefined); if (user) loadBranches() }, [user?.id])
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
  const boss = ['owner', 'manager'].includes(me?.role), keeper = boss || me?.role === 'storekeeper'
  const tabs = me?.role === 'driver' ? ['Deliveries'] : [me?.role !== 'storekeeper' && 'Deliveries', me?.role !== 'storekeeper' && 'Till', me?.role !== 'storekeeper' && 'Sales', me?.role !== 'storekeeper' && 'Customers', 'Cash & stock', boss && 'Reports', boss && 'Accounts', me?.role === 'owner' && 'Payroll', boss && 'Products', keeper && 'Buying',
    me?.role !== 'storekeeper' && 'Online', keeper && 'Team', me?.role === 'owner' && 'Settings'].filter(Boolean)
  useEffect(() => { if (me) setTab(me.role === 'driver' ? 'Deliveries' : me.role === 'storekeeper' ? 'Buying' : 'Till') }, [me?.role])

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
        <select value={branch} disabled={locked} onChange={e => { setBranch(e.target.value); setSold(undefined) }}>
          {branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}
        </select>
        {tabs.map(t => <button key={t} className={t === tab ? '' : 'alt'} onClick={() => setTab(t)}>{t}</button>)}
        <button className="alt" disabled={locked} onClick={() => db.auth.signOut()}>Sign out</button>
      </section>
      {me && <>
        <Offline db={db} userId={user.id} onSent={loadProducts} />
        {!['storekeeper', 'driver'].includes(me.role) && <div hidden={tab !== 'Till'}><Till key={branch} db={db} me={me} branch={branch} products={products} onLock={setLocked}
          onSold={id => { setSold(id); setTab('Sales'); loadProducts() }} /></div>}
        {tab === 'Customers' && <Customers db={db} me={me} branch={branch} />}
        {tab === 'Reports' && <Reports db={db} me={me} branch={branch} products={products} />}
        {tab === 'Deliveries' && <Deliveries db={db} me={me} branch={branch} />}
        {tab === 'Accounts' && <Accounts db={db} me={me} branches={branches} />}
        {tab === 'Payroll' && <Payroll db={db} me={me} />}
        {tab === 'Sales' && <Sales db={db} role={me.role} branch={branch} tick={products} openId={sold} />}
        {tab === 'Cash & stock' && <Counter db={db} me={me} branch={branch} products={products} onChange={loadProducts} />}
        {tab === 'Products' && <>
          <form onSubmit={addProduct}><h2>Add product</h2>
            <input name="sku" placeholder="SKU" required /><input name="name" placeholder="Name" required />
            <input name="unit" placeholder="Base unit, e.g. bag" required />
            <input name="price" type="number" min="0" step="0.01" placeholder="Retail price KSh" required />
            <input name="qty" type="number" min="0" step="any" placeholder="Opening stock" /><button>Save</button>
          </form>
          <Units db={db} me={me} products={products} onChange={loadProducts} />
          <Catalogue db={db} me={me} products={products} onChange={loadProducts} />
        </>}
        {tab === 'Buying' && <Purchasing db={db} me={me} branch={branch} products={products} onChange={loadProducts} />}
        {tab === 'Online' && <Online db={db} me={me} branch={branch} onChange={loadProducts} />}
        {tab === 'Team' && <Team db={db} me={me} branches={branches} branch={branch} products={products} onChange={() => { loadBranches(); loadProducts() }} />}
        {tab === 'Settings' && <Settings db={db} me={me} />}
      </>}
    </>}
  </main>
}
