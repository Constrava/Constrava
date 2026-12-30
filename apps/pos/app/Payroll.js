'use client'
import { useEffect, useRef, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export default function Payroll({ db, me }) {
  const [staff, setStaff] = useState([]), [runs, setRuns] = useState([]), [run, setRun] = useState(), [slips, setSlips] = useState([]), [rates, setRates] = useState(), [msg, setMsg] = useState('')
  const key = useRef()
  async function load(id = run) {
    setStaff((await db.from('employees').select('*').order('name')).data ?? [])
    setRuns((await db.from('payroll_runs').select('*').order('month', { ascending: false }).limit(12)).data ?? [])
    setRates((await db.from('payroll_rates').select('config').maybeSingle()).data?.config ?? {})
    if (id) setSlips((await db.from('payslips').select('*').eq('run_id', id).order('name')).data ?? [])
  }
  useEffect(() => { load() }, [])
  const act = async (query, done, el) => { const r = await query; setMsg(r.error ? r.error.message : done); if (!r.error) { el?.reset(); key.current = undefined; load(r.data?.length === 36 ? r.data : run) } return r }
  const current = runs.find(r => r.id === run)
  return <>
    <p role="status">{msg}</p>
    <form onSubmit={e => act(db.from('employees').insert({ tenant_id: me.tenant_id, ...values(e) }), 'Employee added.', e.target)}>
      <h2>New employee</h2><input name="name" placeholder="Name" required /><input name="kra_pin" placeholder="KRA PIN" /><input name="phone" placeholder="Phone" />
      {[['basic', 'Basic pay'], ['allowances', 'Allowances'], ['deductions', 'Other deductions']].map(([n, l]) => <input key={n} name={n} type="number" min="0" step="0.01" placeholder={l} required />)}<button>Add</button>
    </form>
    <section><h2>Employees</h2>{staff.map(s => <form className="row" key={s.id} onSubmit={e => { const f = values(e); act(db.from('employees').update({ ...f, active: !!f.active }).eq('id', s.id), 'Saved.') }}>
      <span>{s.name}</span>{['basic', 'allowances', 'deductions'].map(n => <input key={n} name={n} type="number" min="0" step="0.01" aria-label={n} defaultValue={s[n]} />)}
      <label><input type="checkbox" name="active" defaultChecked={s.active} /> Active</label><button>Save</button></form>)}</section>
    <form onChange={() => { key.current = undefined }} onSubmit={e => { const f = values(e); key.current ??= crypto.randomUUID(); act(db.rpc('give_advance', { p_key: key.current, p_employee: f.employee, p_amount: f.amount, p_from: f.from }), 'Advance recorded.', e.target) }}>
      <h2>Salary advance</h2><select name="employee">{staff.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}</select><input name="amount" type="number" min="0.01" step="0.01" placeholder="Amount" required />
      <select name="from"><option value="1000">from cash</option><option value="1010">from M-Pesa</option><option value="1020">from bank</option></select><button>Save</button>
    </form>
    <form onSubmit={async e => { const f = values(e); const r = await act(db.rpc('run_payroll', { p_tenant: me.tenant_id, p_month: f.month + '-01' }), 'Draft ready. Check it before approving.'); if (r.data) setRun(r.data) }}>
      <h2>Run payroll</h2><input name="month" type="month" required /><button>Calculate</button>
      {runs.map(r => <button type="button" className="alt" key={r.id} onClick={() => { setRun(r.id); load(r.id) }}>{r.month.slice(0, 7)} {r.status}</button>)}
    </form>
    {current && <section className="receipt"><h2>Payslips {current.month.slice(0, 7)} ({current.status})</h2>
      {slips.map(p => <div className="wide" key={p.employee_id}><strong>{p.name}: net KSh {p.net}</strong>
        <p>Gross {p.gross} · NSSF {p.nssf} · SHIF {p.shif} · Housing {p.housing} · PAYE {p.paye} · Advance {p.advance} · Other {p.other} · Employer cost {p.employer}</p></div>)}
      {current.status === 'draft' && <button onClick={() => act(db.rpc('approve_payroll', { p_run: run }), 'Approved and posted to the books.')}>Approve</button>}
      {current.status === 'approved' && ['1020', '1010', '1000'].map(a => <button key={a} onClick={() => act(db.rpc('pay_payroll', { p_run: run, p_from: a }), 'Salaries marked paid.')}>Paid from {a === '1020' ? 'bank' : a === '1010' ? 'M-Pesa' : 'cash'}</button>)}
      <button onClick={() => window.print()}>Print</button>
    </section>}
    {rates && <form onSubmit={e => { const f = values(e); try { act(db.from('payroll_rates').upsert({ tenant_id: me.tenant_id, config: JSON.parse(f.config || '{}') }), 'Rates saved.') } catch { setMsg('That is not valid.') } }}>
      <h2>Rate changes (for your accountant)</h2><small>Leave as {'{}'} for the 2026 defaults. Example: {'{"relief":2400,"shif_rate":2.75}'}</small>
      <textarea name="config" rows="3" className="wide" defaultValue={JSON.stringify(rates)} /><button>Save</button></form>}
  </>
}
