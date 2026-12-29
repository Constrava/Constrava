import { brand } from '../../brand'
export async function GET(_, { params }) {
  const { shop } = await params, s = await brand(shop)
  if (!s) return new Response('Not found', { status: 404 })
  const path = '/' + encodeURIComponent(shop)
  return Response.json({ name: s.brand, short_name: s.brand.slice(0, 12), id: path, start_url: path, scope: path, display: 'standalone',
    background_color: '#faf9f6', theme_color: s.colour, icons: [{ src: path + '/icon.svg', sizes: 'any', type: 'image/svg+xml' }] },
    { headers: { 'Content-Type': 'application/manifest+json' } })
}
