# CHKPS Square Integration (Phase A + B)

## Phase A — OAuth connection
- Portal "Connect Square" button redirects to Square's authorize URL.
- Square redirects back to the `square-oauth-callback` edge function, which
  exchanges the code for tokens, fetches the merchant/location, and stores the
  connection in `square_connections` (tokens in Supabase Vault).
- Edge function env vars (set in `supabase/selfhost/.env`):
  `SQUARE_CLIENT_ID`, `SQUARE_CLIENT_SECRET`, `PORTAL_URL`.

## Phase B — Daily sync
- `square_sync.py` polls Square Orders API for each active connection and
  imports new orders via `import_square_order` RPC (idempotent).
- Unmapped Square catalog items are tagged `unmapped` in `square_item_mappings`
  for staff review in the staff dashboard.
- Run manually: `python3 square_sync.py --config config.json`
- Schedule daily via systemd timer (see SETUP.md).

## SKU mapping
New clients' Square SKUs won't match CHKPS products initially. Staff review
unmapped items (`square_unmapped_items` view) and map them to products over time.
Each new client goes through this onboarding step.