# CHKPS - 3PL ERP

Lightweight, modular ERP for a small 3PL (third-party logistics) hub in
Richmond, VA. Customers (3PL clients) send us their inventory; we log, hold,
pack, and ship it against their orders, and deliver on weekly routes.

**Status:** planning / scaffold. Target go-live: March–April 2027.

Completely separate from the RBF daily-production pipeline and the Chickentown
(CPS) ERP. New Supabase project, new repo, new data. Reuses the *patterns*
(proven in those repos) but not their schemas or code paths.

## Core principles

- **Modular:** each capability (receiving, inventory, orders, packing, delivery,
  reporting) is an independent module with its own tables, RLS, and UI tab.
  Features can be added without rewriting the core.
- **Lightweight:** static PWA front end + Supabase (Postgres/Auth/RLS/Edge
  Functions/Storage). No heavy app server. Mirrors the Chickentown ERP approach.
- **Host-independent:** config via env/`config.*` files (never committed);
  containerized local components (Docker Compose); relative paths only; cloud
  Supabase as the system of record so the data survives a machine move.
- **Append-only money trail:** receiving, stock movement, packing, and delivery
  events are append-only ledger rows + audit triggers. Corrections are
  reversing entries, never edits (same discipline as CPS `stock_ledger`).
- **RLS is the security boundary:** anon key is public by design; all access
  control lives in Postgres RLS + SECURITY DEFINER RPCs.

## Architecture

```mermaid
flowchart LR
  CLIENTS[3PL clients<br/>send inventory + orders] -->|inventory| RCV[Receiving PWA<br/>staff phones]
  RCV --> SUP[(Supabase<br/>CHKPS project)]
  CLIENTS -->|orders (portal/CSV)| ORD[Orders module]
  ORD --> SUP
  SUP --> STAFF[Staff dashboard<br/>inventory / orders / packing / delivery]
  STAFF --> DRVR[Driver check-off<br/>delivery route]
  DRVR --> SUP
  SUP --> RPT[Reports / exports]
  SUP -.optional local agent.-> LABEL[Label printer agent<br/>Docker]
```

- `web/receive/` — staff receiving PWA (offline queue, like RBF PWA).
- `web/staff/` — staff dashboard (inventory, orders, packing, delivery, reports).
- `web/customer/` — (later) client portal for order submission.
- `supabase/` — migrations, RLS, RPCs, edge functions, seed, and `selfhost/`
  (portable Supabase stack: compose + .env).
- `docker/` — compose serving the static web apps locally.
- Backend is **self-hosted Supabase** (podman/docker compose). Studio at
  http://localhost:8000 (basic auth from .env). API at http://localhost:8000.

## Modules (base skeleton)

1. **Receiving / Intake** — log inventory received from clients (SKU, lot,
   qty, condition, location, photos). Append to `stock_ledger` (`receive`).
2. **Inventory** — on-hand by client/SKU/lot/location; adjustments; cycle counts.
3. **Orders** — client orders (header + lines); status flow
   `received → picking → packed → shipped → delivered`.
4. **Packing / Fulfillment** — check off packed lines; create shipments.
5. **Delivery** — build weekly routes; driver check-off; proof of delivery.
6. **Reporting** — inventory on hand, order status, delivery performance.

See `PLAN.md` for phases and milestones. See `docs/` for detail as it lands.
