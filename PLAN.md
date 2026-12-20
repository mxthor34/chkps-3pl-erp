# CHKPS - 3PL ERP — Plan of Action

Target go-live: **March–April 2027** (small 3PL hub, Richmond VA).
Today: Dec 2026. Plan is phased so each phase is shippable and testable on
this machine before migration.

## Phase 0 — Decide & scaffold (now, Dec 2026)  ✅ in progress

- [x] Create project repo `chkps-3pl-erp` (this folder).
- [ ] Confirm tenant model: single warehouse + many 3PL clients (recommended)
  vs. multi-warehouse. Start single-warehouse; design schema with `warehouse_id`
  nullable for later.
- [ ] Confirm order intake channel: client portal (self-serve) vs. staff enters
  from emailed/CSV orders. **Recommendation:** staff-entered from emailed orders
  for v1 (faster, no client auth complexity); portal in Phase 4.
- [ ] Confirm delivery proof: signature capture / photo / both. Recommend photo
  + timestamp + driver initials for v1.
- [ ] Confirm labels: do we need printed labels at receive/pack? If yes, reuse
  CPS station-agent pattern in Docker. If no, skip hardware entirely.
- [x] Backend decision: **self-hosted Supabase via Docker/podman-compose**
  (user chose). Dev stack running at 127.0.0.1 (Studio :8000, API :8000).
  Keeps RBF/CPS cloud projects untouched. Host-independent: compose file + .env
  + volumes; migrate by moving the whole stack directory.
- [ ] User creates the new free org in app.supabase.com; agent then creates the
  project via CLI (`supabase projects create`) and links it.
- [ ] Register GitHub repo + Pages secrets (follow CPS SETUP.md pattern).

## Phase 1 — Foundation (Jan 2027)

- Supabase schema v1:
  - `clients` (3PL customers), `products` (client SKUs), `warehouses`,
    `locations` (bins).
  - `stock_ledger` (append-only: receive / reserve / ship / adjust / return)
    + `block_mutation` trigger + audit.
  - `receiving_events` (header) + `receiving_lines`.
  - Auth: manager account + staff roles (admin, receiver, packer, driver,
    viewer) via RLS helpers `is_chkps_manager()`, `can_read_chkps()`.
  - Seed data for first client + SKUs.
- RLS policies: clients see only their own data later; staff read/write per role.
- Edge function pattern: controlled writes via service-role RPCs where
  validation matters (receive, ship, deliver).
- Static PWA scaffold + GitHub Pages deploy workflow (copy CPS/rbf pattern).
- Docker Compose for local Supabase dev (`supabase start`) and config.

## Phase 2 — Receiving + Inventory (Feb 2027)

- Receiving PWA (offline queue, like RBF): scan/type SKU, lot, qty, condition,
  location, photo. Submit → Supabase.
- Staff dashboard "Receiving" tab + "Inventory" tab (on-hand by client/SKU/lot,
  location, age).
- Cycle count / adjustment flow (reversing entries).
- Pilot: receive first real inbound with one client.

## Phase 2b — Client portal (build now, iterate before go-live)

- Separate PWA `web/portal/` with client login (Supabase Auth).
- Client sees only their own inventory on hand + shipment status (RLS).
- Client can submit orders directly (in addition to CSV import by staff).
- Iterate UX with one pilot client before go-live.

## Phase 3 — Orders + Packing (Feb–Mar 2027)

- Orders module: create order (client, requested ship date, lines).
- **CSV order import (decided):** clients email a CSV; staff upload it via the
  PWA; CHKPS parses/validates/preview, then commits orders + lines. Define a
  CSV contract (columns) in `docs/ORDER_CSV_CONTRACT.md`. Dedupe by
  (client, order_no). Failed rows reported with reasons; valid rows still import.
- Order status workflow + filters ("sort and sift" views by client/date/status).
- Packing tab: check off packed lines, partial packs, substitutions note.
- Shipment creation; print packing slip + label (HTML/PDF or ZPL via agent).
- Inventory decremented on ship (`ship` ledger entries) with reservation to
  avoid oversell.

## Phase 4 — Delivery (Mar 2027)

- Route builder: group shipments by route/date/driver.
- Driver check-off PWA: mark delivered, capture proof (photo + timestamp).
- Failed delivery / return-to-stock flow (reversing ledger entries).
- Delivery performance report.

## Phase 5 — Client portal + labels (Apr 2027+, optional)

- Client login to submit orders + view inventory (RLS: own data only).
- Label printing agent (Docker): reuse CPS station pattern (ZPL renderer,
  printer, offline queue, Supabase client) but **simplified**: no scale/weight
  feed, no logos/graphics. Label content = order contents + customer address +
  delivery date.

## Phase 6 — Migration readiness (before go-live)  ✅ done

- [x] Restore procedure documented: `docs/MIGRATION_RUNBOOK.md`.
- [x] Full dump → restore tested locally (orders 4, ledger 6, clients 1,
  staff 1, client 1, auth users 2). Non-fatal warnings documented.
- [x] No machine-specific absolute paths in app code; config via env/config.js.
- [ ] Rotate demo secrets before production use.

## Data model sketch (core)

```
clients(id, name, code, active)
products(id, client_id, sku, name, ..., active)
warehouses(id, name, code)
locations(id, warehouse_id, code, name)
inventory_lots(id, client_id, product_id, lot_code, qty_received, qty_on_hand,
               location_id, received_at, status)
stock_ledger(id, product_id, lot_id, client_id, txn_type, qty, ref_type, ref_id, created_at)  -- append-only
receiving_events(id, client_id, received_at, received_by, notes)
receiving_lines(id, event_id, product_id, lot_code, qty, condition, location_id)
orders(id, client_id, order_no, requested_ship_date, status, created_at)
order_lines(id, order_id, product_id, qty_requested, qty_packed, status)
shipments(id, order_id, shipped_at, carrier, tracking)
shipment_lines(id, shipment_id, order_line_id, qty)
delivery_routes(id, route_date, driver, status)
delivery_stops(id, route_id, shipment_id, seq, status, delivered_at, proof_url)
audit_log(id, entity, entity_id, action, actor, detail, created_at)  -- append-only
```

## Security & ops

- Supabase RLS on every table; service-role keys only in edge functions.
- Anon key public; never ship service_role to clients.
- Encrypted weekly export of key tables to mounted volume (reuse CPS pattern)
  if compliance requires.
- Health checks: reuse `health-check` skill; two consecutive passes after changes.

## Containerization / host-independence checklist

- [ ] No absolute paths in code; use env vars + relative paths.
- [ ] All secrets in env/config (gitignored) with `*.example.*` templates.
- [ ] Docker Compose for local dev + optional agent.
- [ ] Supabase cloud = system of record; local state only caches/queues.
- [ ] Restore runbook tested on a clean machine before go-live.

## Decisions recorded

1. Order intake v1: staff uploads client-emailed CSV via PWA; parsed into
   orders/pack action items (see Phase 3). Client portal deferred.
2. Delivery proof: photo + timestamp + driver initials.
3. Labels: yes, reuse CPS print agent in Docker, simplified (no scale, no logos).
4. Warehouse scope: single warehouse (Richmond).
5. Client portal timing: **pending** — see explanation below.

## Client portal — explanation

A "client self-serve portal" means 3PL clients get their own login to CHKPS
to (a) submit orders directly instead of emailing CSV, and (b) view their
inventory on hand / shipment status. Trade-offs:

- Pros: less manual data entry for you; clients get transparency; fewer
  transcription errors.
- Cons: client auth + RLS per client (each client sees only their own data),
  onboarding/support burden, and a second UI surface to maintain.
- Recommendation: defer to Phase 5 (after go-live). Start with staff-entered
  CSV import (Phase 3) which is faster to ship and keeps you in control of
  data quality during the first months. We can add a read-only "my inventory"
  view for clients earlier if a client asks.

## Next concrete step

Once you approve this plan, I'll: create the Supabase project link, write
migration v1 (clients/products/locations/stock_ledger/receiving), seed data,
and scaffold the receiving PWA + staff dashboard following the CPS/rbf patterns.
I will NOT apply migrations or deploy until you confirm.
