# Constrava architecture (v0.1, awaiting approval)
- One TypeScript monorepo, modular monolith: apps/pos, storefront, corporate, platform-admin; packages/db, domain, ui.
- One storefront deployment; the request hostname resolves the tenant.
- Shared Postgres; tenant_id on tenant rows; composite foreign keys block cross-tenant links; RLS guards reads.
- Stock and sales change only through database functions, with a ledger and idempotency keys.
- Supabase Auth; roles per tenant and branch in `memberships`. Shop customers will be separate from staff.
- Offline POS queues sales with idempotency keys. Open: what happens when an offline sale exceeds stock.
- Roadmap: foundations, POS, storefront, corporate site, SaaS billing, construction commerce.
- Open decisions: eTIMS route, payment ownership (proposed: each tenant's own Paybill/Till), company structure.
