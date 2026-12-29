export async function brand(slug) {
  const r = await fetch('https://nepotixrblmsidelwrzc.supabase.co/rest/v1/rpc/shop_get', { method: 'POST', cache: 'no-store',
    headers: { apikey: 'sb_publishable_A-8Yfg3cNFx9JqUkH7zq2Q_wE-oeJMJ', 'Content-Type': 'application/json' }, body: JSON.stringify({ p_key: slug }) })
  return r.ok ? r.json() : null
}
