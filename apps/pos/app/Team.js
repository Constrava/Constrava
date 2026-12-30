'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export function Invites({ db, onJoin }) {
  const [list, setList] = useState([]), [msg, setMsg] = useState('')
  useEffect(() => { db.rpc('my_invites').then(r => setList(r.data ?? [])) }, [])
  const join = async id => { const { error } = await db.rpc('accept_invite', { p_id: id }); error ? setMsg(error.message) : onJoin() }
  return list.map(i => <section key={i.id}>{i.business} invited you as {i.role}. <button onClick={() => join(i.id)}>Join</button> {msg}</section>)
}

export default function Team({ db, me, branches, branch, products, onChange }) {
  const [staff, setStaff] = useState([]), [invites, setInvites] = useState([]), [msg, setMsg] = useState('')
  const key = useRef(), tenant_id = me.tenant_id, owner = me.role === 'owner'
  async function load() {
    if (!owner) return
    setStaff((await db.from('memberships').select('user_id,email,role').neq('role', 'owner')).data ?? [])
    setInvites((await db.from('invites').select('id,email,role')).data ?? [])
  }
  useEffect(() => { load() }, [])
  async function run(e, action, done) {
    const el = e.target, { error } = await action
    setMsg(error ? error.message : done)
    if (!error) { el.reset?.(); key.current = undefined; load(); onChange() }
  }
  const others = branches.filter(b => b.id !== branch)
  return <>
    <p role="status">{msg}</p>
    {others.length > 0 && <form onChange={() => { key.current = undefined }} onSubmit={e => { const f = values(e); key.current ??= crypto.randomUUID()
      run(e, db.rpc('transfer_stock', { p_key: key.current, p_from: branch, p_to: f.to, p_product: f.product, p_qty: f.qty }), 'Stock moved.') }}>
      <h2>Transfer stock from this branch</h2>
      <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}</select>
      <select name="to">{others.map(b => <option key={b.id} value={b.id}>to {b.name}</option>)}</select>
      <input name="qty" type="number" min="0.0001" step="any" placeholder="Quantity (base unit)" required /><button>Move</button>
    </form>}
    {owner && <>
      <form onSubmit={e => run(e, db.from('branches').insert({ tenant_id, name: values(e).name }), 'Branch added.')}>
        <h2>Add branch</h2><input name="name" placeholder="Branch name" required /><button>Add</button>
      </form>
      <form onSubmit={e => { const f = values(e); run(e, db.from('invites').insert({ tenant_id, ...f, email: f.email.toLowerCase() }), 'Invite saved. Ask them to create an account with that email.') }}>
        <h2>Staff</h2><input name="email" type="email" placeholder="Email" required />
        <select name="role"><option>cashier</option><option>storekeeper</option><option>manager</option><option>driver</option></select>
        <select name="branch_id">{branches.map(b => <option key={b.id} value={b.id}>{b.name}</option>)}</select>
        <button>Invite</button>
        {invites.map(i => <div className="row" key={i.id}><span>{i.email} · {i.role} · invited</span>
          <button type="button" onClick={e => run(e, db.from('invites').delete().eq('id', i.id), 'Invite cancelled.')}>Cancel</button></div>)}
        {staff.map(s => <div className="row" key={s.user_id}><span>{s.email} · {s.role}</span>
          <button type="button" onClick={e => run(e, db.rpc('remove_staff', { p_tenant: tenant_id, p_user: s.user_id }), 'Staff removed.')}>Remove</button></div>)}
      </form>
    </>}
  </>
}
