import { brand } from '../../brand'
export async function GET(_, { params }) {
  const s = await brand((await params).shop)
  if (!s) return new Response('Not found', { status: 404 })
  const letter = s.brand.match(/[\p{L}\p{N}]/u)?.[0].toUpperCase() ?? 'S'
  return new Response(`<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512"><rect width="512" height="512" fill="${s.colour}"/><text x="256" y="345" font-size="260" font-family="sans-serif" font-weight="700" text-anchor="middle" fill="#1c1d22">${letter}</text></svg>`,
    { headers: { 'Content-Type': 'image/svg+xml' } })
}
