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
- [ ] Create dedicated Supabase project "CHKPS 3PL" (separate from RBF/CPS).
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

## Phase 3 — Orders + Packing (Feb–Mar 2027)

- Orders module: create order (client, requested ship date, lines).
- Order status workflow + filters ("sort and sift" views by client/date/status).
- Packing tab: check off packed lines, partial packs, substitutions note.
- Shipment creation; print packing slip (HTML/PDF) — no hardware required.
- Inventory decremented on ship (`ship` ledger entries) with reservation to
  avoid oversell.

## Phase 4 — Delivery (Mar 2027)

- Route builder: group shipments by route/date/driver.
- Driver check-off PWA: mark delivered, capture proof (photo + timestamp).
- Failed delivery / return-to-stock flow (reversing ledger entries).
- Delivery performance report.

## Phase 5 — Client portal + labels (Apr 2027+, optional)

- Client login to submit orders + view inventory (RLS: own data only).
- Label printing agent (Docker) if needed (reuse CPS station pattern).

## Phase 6 — Migration readiness (before go-live)

- Document restore procedure: Supabase project backup + repo clone + env setup.
- Test full restore on a second machine/container before cutover.
- Confirm no machine-specific absolute paths; all via env/config.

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

## Open decisions (need your input)

1. Order intake channel for v1 (portal vs. staff-entered).
2. Delivery proof method.
3. Label printing needed at start?
4. Single vs. multi-warehouse.
5. Client self-service portal timing.

## Next concrete step

Once you approve this plan, I'll: create the Supabase project link, write
migration v1 (clients/products/locations/stock_ledger/receiving), seed data,
and scaffold the receiving PWA + staff dashboard following the CPS/rbf patterns.
I will NOT apply migrations or deploy until you confirm.
