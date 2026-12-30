'use client'
import { useEffect, useState } from 'react'
const NAME = 'pos-queue'
export const read = () => { try { return JSON.parse(localStorage.getItem(NAME)) ?? [] } catch { return [] } }
const write = q => { localStorage.setItem(NAME, JSON.stringify(q)); dispatchEvent(new Event(NAME)) }
export const enqueue = item => write([...read().filter(x => x.key !== item.key), item])
export const remember = (k, v) => { try { localStorage.setItem('pos-' + k, JSON.stringify(v)) } catch {} }
export const recall = k => { try { return JSON.parse(localStorage.getItem('pos-' + k)) } catch { return null } }

let sending = false
export default function Offline({ db, userId, onSent }) {
  const [queue, setQueue] = useState([])
  async function flush() {
    if (sending) return
    sending = true
    let sent = 0
    for (const s of read().filter(x => x.user === userId)) {
      const { error } = await db.rpc('offline_sale', { p_key: s.key, p_branch: s.branch, p_lines: s.lines, p_sold_at: s.at })
      if (error && !error.code) break
      write(error ? read().map(x => x.key === s.key ? { ...x, error: error.message } : x) : read().filter(x => x.key !== s.key))
      if (!error) sent++
    }
    sending = false
    if (sent) onSent()
  }
  useEffect(() => {
    navigator.serviceWorker?.register('/sw.js').catch(() => {})
    const show = () => setQueue(read())
    show(); flush()
    addEventListener(NAME, show); addEventListener('online', flush)
    const timer = setInterval(flush, 30000)
    return () => { removeEventListener(NAME, show); removeEventListener('online', flush); clearInterval(timer) }
  }, [userId])
  if (!queue.length) return null
  return <section><strong>{queue.length} sale(s) on this device not yet sent.</strong> <button onClick={flush}>Send now</button>
    {queue.filter(x => x.error).map(x => <div className="row" key={x.key}>KSh {x.total}: {x.error}</div>)}
    {queue.some(x => x.user !== userId) && <div className="row">Some were made by another user, who must sign in to send them.</div>}
  </section>
}
