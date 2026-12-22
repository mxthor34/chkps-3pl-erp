-- CHKPS: allow 'square' as an order source.

alter table public.orders drop constraint if exists orders_source_check;
alter table public.orders add constraint orders_source_check
  check (source in ('manual', 'csv', 'portal', 'square'));