import Shop from '../Shop'
export async function generateMetadata({ params }) {
  return { manifest: `/${encodeURIComponent((await params).shop)}/manifest.webmanifest` }
}
export default async function P({ params }) { return <Shop slug={(await params).shop} /> }
