// M-Pesa STK push. A payment is "paid" only when Safaricom's query API says so.
import { createClient } from 'npm:@supabase/supabase-js@2.49.4'
const URL_ = Deno.env.get('SUPABASE_URL')!
const admin = createClient(URL_, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type' }
const reply = (body: unknown) => Response.json(body, { headers: cors })

async function daraja(tenant: string, path: string, body: Record<string, unknown>) {
  const { data: c } = await admin.from('mpesa_settings').select('*').eq('tenant_id', tenant).single()
  const host = c.env === 'production' ? 'https://api.safaricom.co.ke' : 'https://sandbox.safaricom.co.ke'
  const auth = await fetch(host + '/oauth/v1/generate?grant_type=client_credentials', { headers: { Authorization: 'Basic ' + btoa(c.consumer_key + ':' + c.consumer_secret) } })
  if (!auth.ok) throw new Error('Safaricom rejected the Daraja keys')
  const Timestamp = new Date(Date.now() + 3 * 3600e3).toISOString().replace(/\D/g, '').slice(0, 14)
  const full: Record<string, unknown> = { BusinessShortCode: c.shortcode, Password: btoa(c.shortcode + c.passkey + Timestamp), Timestamp, ...body }
  if (full.PartyA) Object.assign(full, { PartyB: c.till ?? c.shortcode, TransactionType: c.till ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline' })
  const r = await fetch(host + path, { method: 'POST', headers: { Authorization: 'Bearer ' + (await auth.json()).access_token, 'Content-Type': 'application/json' }, body: JSON.stringify(full) })
  return r.json()
}

async function confirm(row: any) {
  if (row.status !== 'pending' || !row.checkout_id) return row
  const q = await daraja(row.tenant_id, '/mpesa/stkpushquery/v1/query', { CheckoutRequestID: row.checkout_id })
  if (q.ResultCode === undefined || String(q.ResultCode) === '4999') return row // still waiting
  const change = { status: String(q.ResultCode) === '0' ? 'paid' : 'failed', detail: q.ResultDesc }
  await admin.from('mpesa_requests').update(change).eq('id', row.id).eq('status', 'pending')
  return { ...row, ...change }
}
const byId = async (id: string) => (await admin.from('mpesa_requests').select('*').eq('id', id).single()).data

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const body = await req.json()
    const token = new URL(req.url).searchParams.get('cb')
    if (token) { // callback from Safaricom: unsigned, so it only supplies the receipt code
      const cb = body?.Body?.stkCallback
      const { data: row } = await admin.from('mpesa_requests').select('*').eq('token', token).single()
      if (row && cb?.CheckoutRequestID === row.checkout_id) {
        const receipt = cb.CallbackMetadata?.Item?.find((i: any) => i.Name === 'MpesaReceiptNumber')?.Value
        if (String(cb.ResultCode) === '0' && receipt && !row.receipt) await admin.from('mpesa_requests').update({ receipt }).eq('id', row.id)
        await confirm(row)
      }
      return reply({ ResultCode: 0, ResultDesc: 'Accepted' })
    }
    const user = createClient(URL_, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } })
    if (body.action === 'start') {
      const { data: fresh, error } = await user.rpc('start_mpesa', { p_key: body.id, p_branch: body.branch, p_phone: body.phone, p_amount: body.amount })
      if (error) return reply({ error: error.message })
      if (!fresh) return reply({ ok: true })
      const row = await byId(body.id)
      const r = await daraja(row.tenant_id, '/mpesa/stkpush/v1/processrequest', { Amount: row.amount, PartyA: row.phone, PhoneNumber: row.phone,
        CallBackURL: `${URL_}/functions/v1/pay?cb=${row.token}`, AccountReference: row.id.slice(0, 12), TransactionDesc: 'Purchase' })
      const ok = r.ResponseCode === '0'
      await admin.from('mpesa_requests').update(ok ? { checkout_id: r.CheckoutRequestID } : { status: 'failed', detail: r.errorMessage ?? r.ResponseDescription }).eq('id', row.id)
      return reply(ok ? { ok: true } : { error: r.errorMessage ?? 'Safaricom did not accept the request' })
    }
    const { data: mine } = await user.from('mpesa_requests').select('id').eq('id', body.id).maybeSingle() // row-level security decides
    if (!mine) return reply({ error: 'not found' })
    const row = await confirm(await byId(body.id))
    return reply({ status: row.status, receipt: row.receipt, detail: row.detail })
  } catch (e) {
    return reply({ error: (e as Error).message })
  }
})
