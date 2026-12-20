-- CHKPS: rename order statuses. 'received'/'picking' -> 'new'.
-- Final statuses: new, packed, shipped, delivered, cancelled.

-- drop old constraint first so 'new' is allowed
alter table public.orders drop constraint if exists orders_status_check;

-- migrate existing rows
update public.orders set status = 'new' where status in ('received', 'picking');

-- add new constraint
alter table public.orders add constraint orders_status_check
  check (status in ('new', 'packed', 'shipped', 'delivered', 'cancelled'));

-- default
alter table public.orders alter column status set default 'new';