'use client'
import { useEffect, useRef, useState } from 'react'

export default function MpesaPrompt({ db, branch, amount, onPaid }) {
  const [phone, setPhone] = useState(''), [msg, setMsg] = useState(''), [busy, setBusy] = useState(false), [paid, setPaid] = useState([])
  const alive = useRef(true)
  const recent = () => db.from('mpesa_requests').select('id,receipt,amount,phone').eq('branch_id', branch).eq('status', 'paid').not('receipt', 'is', null)
    .order('created_at', { ascending: false }).limit(3).then(r => setPaid(r.data ?? []))
  useEffect(() => { alive.current = true; recent(); return () => { alive.current = false } }, [])
  const call = async body => { const { data, error } = await db.functions.invoke('pay', { body }); return error ? { error: 'Could not reach the payment service.' } : data }
  async function send() {
    const number = phone.replace(/\D/g, '').replace(/^0/, '254'), id = crypto.randomUUID()
    setBusy(true); setMsg('Sending prompt…')
    let r = await call({ action: 'start', id, branch, phone: number, amount: Math.ceil(amount) })
    if (r.ok) {
      setMsg('Ask the customer to enter their PIN.')
      for (let i = 0; i < 20 && alive.current; i++) {
        await new Promise(done => setTimeout(done, 4000))
        r = await call({ action: 'check', id })
        if (r.status === 'failed' || (r.status === 'paid' && (r.receipt || i > 5))) break
      }
    }
    if (!alive.current) return
    setBusy(false); recent()
    if (r.status === 'paid') { setMsg(r.receipt ? 'Payment confirmed.' : 'Paid, but type the code from the customer’s SMS.'); r.receipt && onPaid(r.receipt) }
    else setMsg(r.error ?? r.detail ?? 'Not confirmed. Check the customer’s SMS before trying again.')
  }
  return <>
    <input type="tel" placeholder="Customer phone 07…" value={phone} onChange={e => setPhone(e.target.value)} />
    <button type="button" className="alt" disabled={busy || !(amount > 0) || phone.replace(/\D/g, '').length < 10} onClick={send}>Send M-Pesa prompt</button>
    <small role="status">{msg}</small>
    {paid.map(p => <button type="button" className="alt" key={p.id} onClick={() => onPaid(p.receipt)}>Use {p.receipt} · KSh {p.amount} · {p.phone.slice(-4)}</button>)}
  </>
}
