-- CHKPS: store geocoded coordinates on orders for route optimization.

alter table public.orders add column if not exists ship_to_lat double precision;
alter table public.orders add column if not exists ship_to_lon double precision;