'use client'
import { useEffect, useState } from 'react'
const values = e => { e.preventDefault(); return Object.fromEntries(new FormData(e.target)) }

export function Settings({ db, me }) {
  const [s, setS] = useState(), [msg, setMsg] = useState('')
  useEffect(() => { db.from('business_settings').select('*').maybeSingle().then(r => r.error ? setMsg(r.error.message) : setS(r.data ?? {})) }, [])
  if (!s) return <p>{msg}</p>
  return <><form onSubmit={async e => { const f = values(e), el = e.target
    const { error } = await db.rpc('set_mpesa', { p_tenant: me.tenant_id, p_env: f.env, p_shortcode: f.shortcode, p_till: f.till, p_key: f.key, p_secret: f.secret, p_passkey: f.passkey })
    setMsg(error ? error.message : 'M-Pesa settings saved.'); if (!error) el.reset() }}>
    <h2>M-Pesa (Daraja)</h2><small>Saved keys are never shown again.</small>
    <select name="env"><option value="sandbox">Test (sandbox)</option><option value="production">Live</option></select>
    <input name="shortcode" placeholder="Paybill or store number" required /><input name="till" placeholder="Till number (Buy Goods only)" />
    {[['key', 'Consumer key'], ['secret', 'Consumer secret'], ['passkey', 'Passkey']].map(([n, l]) => <input key={n} name={n} type="password" autoComplete="off" placeholder={l} required />)}
    <button>Save M-Pesa settings</button>
  </form>
  <form onSubmit={async e => { const f = values(e)
    const { error } = await db.from('business_settings').upsert({ ...f, vat_enabled: !!f.vat_enabled, tenant_id: me.tenant_id })
    setMsg(error ? error.message : 'Saved.') }}>
    <h2>Receipt and tax details</h2><p role="status">{msg}</p>
    {[['legal_name', 'Business name'], ['tax_pin', 'KRA PIN'], ['phone', 'Phone'], ['address', 'Address'], ['footer', 'Receipt footer']].map(([k, l]) =>
      <input key={k} name={k} placeholder={l} defaultValue={s[k] ?? ''} />)}
    <label><input type="checkbox" name="vat_enabled" defaultChecked={s.vat_enabled} /> Charge VAT (shelf prices include it)</label>
    <label>VAT rate % <input type="number" name="vat_rate" step="0.01" min="0" max="50" defaultValue={s.vat_rate ?? 16} required /></label>
    <button>Save</button>
  </form></>
}

export function Units({ db, me, products, onChange }) {
  const [msg, setMsg] = useState('')
  const run = async (e, query) => { const el = e.target, { error } = await query; setMsg(error ? error.message : 'Saved.'); if (!error) { el.reset(); onChange() } }
  const pick = <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name} ({p.base_unit})</option>)}</select>
  return <>
    <p role="status">{msg}</p>
    <form onSubmit={e => { const f = values(e); run(e, db.from('product_prices').upsert({ tenant_id: me.tenant_id, product_id: f.product, unit: f.unit.trim(), factor: f.factor, tier: f.tier, price: f.price })) }}>
      <h2>Selling units and price levels</h2>{pick}
      <input name="unit" placeholder="Unit, e.g. pallet" required /><input name="factor" type="number" min="0.0001" step="any" placeholder="Base units in one" required />
      <select name="tier">{['retail', 'wholesale', 'bulk', 'contractor'].map(t => <option key={t}>{t}</option>)}</select>
      <input name="price" type="number" min="0" step="0.01" placeholder="Price KSh" required /><button>Save price</button>
    </form>
    <form onSubmit={e => { const f = values(e); run(e, db.from('products').update({ tax_class: f.tax_class, ...(f.barcode && { barcode: f.barcode.trim() }) }).eq('id', f.product)) }}>
      <h2>Barcode and tax class</h2>{pick}<input name="barcode" placeholder="Scan barcode" />
      <select name="tax_class"><option value="standard">Standard VAT</option><option value="zero">Zero rated</option><option value="exempt">Exempt</option></select><button>Save</button>
    </form>
  </>
}
