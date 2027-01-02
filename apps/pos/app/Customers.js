'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export default function Customers({ db, me, branch }) {
  const [list, setList] = useState([]), [open, setOpen] = useState(), [sales, setSales] = useState([]), [msg, setMsg] = useState('')
  const boss = me.role !== 'cashier', keys = useRef({})
  const load = () => db.from('customer_balances').select('*').order('name').then(r => r.error ? setMsg(r.error.message) : setList(r.data))
  useEffect(() => { load() }, [])
  async function statement(id) {
    setOpen(id); setSales([])
    const { data, error } = await db.from('sales').select('id,total,created_at,payments(amount),returns(value,refund)').eq('customer_id', id).order('created_at')
    error ? setMsg(error.message) : setSales(data)
  }
  const due = s => s.total - s.payments.reduce((t, p) => t + Number(p.amount), 0) - s.returns.reduce((t, r) => t + r.value - r.refund, 0)
  async function run(e, query, done) {
    const el = e.target, { error } = await query
    setMsg(error ? error.message : done)
    if (!error) { el.reset(); load(); if (open) statement(open) }
    return !error
  }
  const who = list.find(c => c.id === open)
  return <>
    <p role="status">{msg}</p>
    <form onSubmit={e => { const f = values(e); run(e, db.from('customers').insert({ tenant_id: me.tenant_id, name: f.name, phone: f.phone, kra_pin: f.pin || null, credit_limit: f.limit || 0 }), 'Customer added.') }}>
      <h2>New customer</h2><input name="name" placeholder="Name" minLength={2} required /><input name="phone" placeholder="Phone" required /><input name="pin" placeholder="KRA PIN (optional)" />
      {boss && <input name="limit" type="number" min="0" step="0.01" placeholder="Credit limit KSh" />}<button>Add</button>
    </form>
    <section><h2>Customers</h2>
      {list.map(c => <div className="row" key={c.id}><span>{c.name} · {c.phone} · owes {c.balance} of {c.credit_limit}</span><button onClick={() => statement(c.id)}>Statement</button></div>)}
    </section>
    {who && <section className="receipt"><h2>Statement: {who.name}, {new Date().toLocaleDateString('en-KE')}</h2>
      <form onChange={() => delete keys.current.all} onSubmit={async e => { const f = values(e); keys.current.all ??= crypto.randomUUID()
        const ok = await run(e, db.rpc('pay_customer', { p_key: keys.current.all, p_branch: branch, p_customer: who.id, p_method: f.method, p_amount: f.amount, p_reference: f.method === 'cash' ? null : f.reference }), 'Payment applied, oldest first.')
        if (ok) delete keys.current.all }}>
        <input name="amount" type="number" min="0.01" step="0.01" placeholder="Pay across invoices (this branch)" required />
        <select name="method"><option value="cash">Cash</option><option value="mpesa_manual">M-Pesa</option></select><input name="reference" placeholder="M-Pesa code" /><button>Apply</button>
      </form>
      {sales.map(s => <form className="row" key={s.id} onChange={() => delete keys.current[s.id]} onSubmit={async e => { const f = values(e); keys.current[s.id] ??= crypto.randomUUID()
        const ok = await run(e, db.rpc('record_payment', { p_sale: s.id, p_key: keys.current[s.id], p_method: f.method, p_amount: f.amount, p_reference: f.method === 'cash' ? null : f.reference }), 'Payment recorded.')
        if (ok) delete keys.current[s.id] }}>
        <span>{new Date(s.created_at).toLocaleDateString('en-KE')} · {s.id.slice(0, 8).toUpperCase()} · KSh {s.total} · due {due(s).toFixed(2)}</span>
        {due(s) > 0 && <span><input name="amount" type="number" min="0.01" step="0.01" max={due(s).toFixed(2)} placeholder="Amount" required />
          <select name="method"><option value="cash">Cash</option><option value="mpesa_manual">M-Pesa</option></select><input name="reference" placeholder="M-Pesa code" /><button>Pay</button>{me.role === 'owner' && <button type="button" className="alt" onClick={e => { if (!confirm('Write off ' + due(s).toFixed(2) + ' as bad debt?')) return
            run({ target: e.target.form }, db.rpc('write_off', { p_key: crypto.randomUUID(), p_sale: s.id, p_amount: due(s).toFixed(2) }), 'Debt written off.') }}>Write off</button>}</span>}
      </form>)}
      <div className="row"><strong>Total owed</strong><strong>KSh {who.balance}</strong></div>
      {boss && <form onSubmit={e => { const f = values(e); run(e, db.from('customers').update({ credit_limit: f.limit }).eq('id', who.id), 'Limit updated.') }}>
        <input name="limit" type="number" min="0" step="0.01" placeholder="New credit limit" required /><button>Set limit</button></form>}
      <button onClick={() => window.print()}>Print statement</button>
    </section>}
  </>
}
