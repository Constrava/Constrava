import Shop from '../Shop'
export default async function P({ params }) { return <Shop slug={(await params).shop} /> }
