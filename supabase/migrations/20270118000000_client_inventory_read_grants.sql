-- CHKPS: grant client (authenticated) read access to inventory_on_hand view
-- and its underlying tables, so the client portal can display inventory.

grant select on public.inventory_on_hand to authenticated, anon;
grant select on public.stock_ledger to authenticated, anon;
grant select on public.products to authenticated, anon;
grant select on public.clients to authenticated, anon;
grant select on public.inventory_lots to authenticated, anon;
grant select on public.locations to authenticated, anon;
