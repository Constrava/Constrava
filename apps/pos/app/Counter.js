'use client'
import { useRef, useState } from 'react'
import { read } from './offline'

export default function Counter({ db, me, branch, products, onChange }) {
  const [msg, setMsg] = useState(''), keys = useRef({})
  async function run(e, name, fn, args, done) {
    e.preventDefault()
    const el = e.target, f = Object.fromEntries(new FormData(el))
    keys.current[name] ??= crypto.randomUUID()
    const { data, error } = await db.rpc(fn, { p_key: keys.current[name], p_branch: branch, ...args(f) })
    setMsg(error ? error.message : done(data))
    if (!error) { delete keys.current[name]; el.reset(); onChange() }
  }
  return <>
    <p role="status">{msg}</p>
    {me.role !== 'storekeeper' && <form onChange={() => delete keys.current.c} onSubmit={e => read().length ? (e.preventDefault(), setMsg('Send the offline sales before closing the cash.')) : run(e, 'c', 'close_cash', f => ({ p_counted: f.counted }),
      v => v == 0 ? 'Cash balances.' : `Cash is ${v > 0 ? 'over' : 'short'} by KSh ${Math.abs(v)}.`)}>
      <h2>Cash-up (takings only, leave out the float)</h2>
      <input name="counted" type="number" min="0" step="0.01" placeholder="Cash counted KSh" required /><button>Close</button>
    </form>}
    {me.role !== 'storekeeper' && <form onChange={() => delete keys.current.x} onSubmit={async e => { e.preventDefault()
      const el = e.target, f = Object.fromEntries(new FormData(el)); keys.current.x ??= crypto.randomUUID()
      const { error } = await db.from('expenses').insert({ id: keys.current.x, tenant_id: me.tenant_id, branch_id: branch, amount: f.amount, category: f.category, note: f.note, from_till: !!f.till })
      setMsg(error && error.code !== '23505' ? error.message : 'Expense recorded.'); if (!error || error.code === '23505') { delete keys.current.x; el.reset() } }}>
      <h2>Expense</h2><input name="amount" type="number" min="0.01" step="0.01" placeholder="Amount KSh" required />
      <input name="category" minLength={2} maxLength={40} placeholder="Category, e.g. Transport" required /><input name="note" placeholder="Note" />
      <label><input type="checkbox" name="till" defaultChecked /> Paid from the till</label><button>Record</button>
    </form>}
    {['owner', 'manager'].includes(me.role) && <form onChange={() => delete keys.current.a} onSubmit={e => run(e, 'a', 'adjust_stock',
      f => ({ p_product: f.product, p_delta: f.delta, p_reason: f.reason }), () => 'Stock adjusted.')}>
      <h2>Stock adjustment</h2>
      <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}</select>
      <input name="delta" type="number" step="any" placeholder="+ or − quantity" required />
      <input name="reason" minLength={3} placeholder="Reason" required /><button>Adjust</button>
    </form>}
  </>
}
