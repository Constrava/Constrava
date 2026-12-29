'use client'
import { useState } from 'react'

export default function Catalogue({ db, me, products, onChange }) {
  const [msg, setMsg] = useState(''), [busy, setBusy] = useState(false)
  async function save(e) {
    e.preventDefault()
    const el = e.target, f = new FormData(el), id = f.get('product'), file = f.get('photo'), change = {}
    if (f.get('category').trim()) change.category = f.get('category').trim()
    setBusy(true)
    if (file.size) {
      const path = `${me.tenant_id}/${id}-${Date.now()}.${file.type.split('/')[1]}`
      const up = await db.storage.from('products').upload(path, file)
      if (up.error) { setBusy(false); return setMsg(up.error.message) }
      change.image_path = path
    }
    const { error } = Object.keys(change).length ? await db.from('products').update(change).eq('id', id) : {}
    setBusy(false); setMsg(error ? error.message : 'Saved.')
    if (!error) { el.reset(); onChange() }
  }
  return <form onSubmit={save}><h2>Photo and category</h2><p role="status">{msg}</p>
    <select name="product">{products.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}</select>
    <input name="category" maxLength={40} placeholder="Category, e.g. Cement" />
    <input name="photo" type="file" accept="image/jpeg,image/png,image/webp" />
    <button disabled={busy || !products.length}>Save</button>
  </form>
}
