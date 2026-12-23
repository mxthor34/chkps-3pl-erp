-- CHKPS - 3PL ERP core.
-- Separate Supabase project from RBF and CPS. Reuses their conventions:
-- SECURITY DEFINER helpers with search_path = '', RLS everywhere, append-only
-- ledgers with block_* triggers + audit.
--
-- Roles: staff_users (admin/receiver/packer/driver/viewer) and client_users
-- (3PL clients logging in to the portal). A given auth.uid is either staff or
-- a client, never both.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- helpers
create table if not exists public.staff_users (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  role       text not null check (role in ('admin','receiver','packer','driver','viewer')),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- clients table (must precede client_users due to FK)

create table if not exists public.clients (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  code       text not null unique,
  contact    text not null default '',
  email      text not null default '',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- now client_users FK is valid (already created above referencing clients? we
-- created client_users before clients). Fix: recreate client_users after clients.
-- To keep idempotent and simple, drop+recreate client_users if needed is risky.
-- Instead, define client_users here:
-- (The earlier create table if not exists for client_users may have failed
-- because clients did not exist. We guard with a DO block.)

do $$
begin
  if not exists (select 1 from information_schema.tables where table_schema='public' and table_name='client_users') then
    create table public.client_users (
      user_id    uuid primary key references auth.users(id) on delete cascade,
      client_id  uuid not null references public.clients(id) on delete cascade,
      active     boolean not null default true,
      created_at timestamptz not null default now()
    );
  end if;
end $$;

create or replace function public.is_chkps_staff()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_users
                 where user_id = auth.uid() and active);
$$;

create or replace function public.is_chkps_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_users
                 where user_id = auth.uid() and active and role = 'admin');
$$;

create or replace function public.can_write_chkps()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_users
                 where user_id = auth.uid() and active
                   and role in ('admin','receiver','packer'));
$$;

create or replace function public.can_drive_chkps()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.staff_users
                 where user_id = auth.uid() and active
                   and role in ('admin','driver'));
$$;

create or replace function public.current_client_id()
returns uuid language sql stable security definer set search_path = '' as $$
  select client_id from public.client_users
   where user_id = auth.uid() and active
   limit 1;
$$;

create or replace function public.is_chkps_client()
returns boolean language sql stable set search_path = '' as $$
  select public.current_client_id() is not null;
$$;

-- ------------------------------------------------------------- master data
create table if not exists public.warehouses (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  code       text not null unique,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.locations (
  id           uuid primary key default gen_random_uuid(),
  warehouse_id uuid not null references public.warehouses(id),
  code         text not null,
  name         text not null default '',
  active       boolean not null default true,
  created_at   timestamptz not null default now(),
  unique (warehouse_id, code)
);

create table if not exists public.products (
  id          uuid primary key default gen_random_uuid(),
  client_id   uuid not null references public.clients(id),
  sku         text not null,
  name        text not null,
  description text not null default '',
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (client_id, sku)
);

create index if not exists products_client_idx on public.products (client_id);

create table if not exists public.inventory_lots (
  id            uuid primary key default gen_random_uuid(),
  client_id     uuid not null references public.clients(id),
  product_id    uuid not null references public.products(id),
  lot_code      text not null,
  received_at   timestamptz not null default now(),
  status        text not null default 'open'
                  check (status in ('open','quarantine','closed','shipped')),
  notes         text not null default '',
  created_at    timestamptz not null default now(),
  unique (client_id, lot_code)
);

create index if not exists inventory_lots_client_idx on public.inventory_lots (client_id);
create index if not exists inventory_lots_product_idx on public.inventory_lots (product_id);

-- ------------------------------------------------------------- transactions
create table if not exists public.stock_ledger (
  id         uuid primary key default gen_random_uuid(),
  client_id  uuid not null references public.clients(id),
  product_id uuid not null references public.products(id),
  lot_id     uuid references public.inventory_lots(id),
  location_id uuid references public.locations(id),
  txn_type   text not null check (txn_type in ('receive','reserve','ship','adjust','return')),
  qty        numeric(12,2) not null,
  ref_type   text not null default '',
  ref_id     uuid,
  actor      text not null default '',
  note       text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists stock_ledger_client_idx on public.stock_ledger (client_id, created_at desc);
create index if not exists stock_ledger_product_idx on public.stock_ledger (product_id, created_at desc);
create index if not exists stock_ledger_lot_idx on public.stock_ledger (lot_id);

create table if not exists public.receiving_events (
  id           uuid primary key default gen_random_uuid(),
  client_id    uuid not null references public.clients(id),
  received_at  timestamptz not null default now(),
  received_by  text not null default '',
  warehouse_id uuid references public.warehouses(id),
  notes        text not null default '',
  created_at   timestamptz not null default now()
);

create index if not exists receiving_events_client_idx on public.receiving_events (client_id, received_at desc);

create table if not exists public.receiving_lines (
  id            uuid primary key default gen_random_uuid(),
  event_id      uuid not null references public.receiving_events(id) on delete cascade,
  client_id     uuid not null references public.clients(id),
  product_id    uuid not null references public.products(id),
  lot_code      text not null,
  lot_id        uuid references public.inventory_lots(id),
  location_id   uuid references public.locations(id),
  qty           numeric(12,2) not null check (qty > 0),
  condition     text not null default 'good'
                  check (condition in ('good','damaged','quarantine')),
  notes         text not null default '',
  created_at    timestamptz not null default now()
);

create index if not exists receiving_lines_event_idx on public.receiving_lines (event_id);

create table if not exists public.orders (
  id                   uuid primary key default gen_random_uuid(),
  client_id            uuid not null references public.clients(id),
  order_no             text not null,
  requested_ship_date  date,
  status               text not null default 'new'
                         check (status in ('new','packed','shipped','delivered','cancelled')),
  source               text not null default 'manual'
                         check (source in ('manual','csv','portal','square')),
  notes                text not null default '',
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  unique (client_id, order_no)
);

create index if not exists orders_client_idx on public.orders (client_id, created_at desc);
create index if not exists orders_status_idx on public.orders (status);

create table if not exists public.order_lines (
  id            uuid primary key default gen_random_uuid(),
  order_id      uuid not null references public.orders(id) on delete cascade,
  client_id     uuid not null references public.clients(id),
  product_id    uuid not null references public.products(id),
  qty_requested numeric(12,2) not null check (qty_requested > 0),
  qty_packed    numeric(12,2) not null default 0 check (qty_packed >= 0),
  status        text not null default 'open'
                  check (status in ('open','packed','shipped','cancelled')),
  notes         text not null default '',
  created_at    timestamptz not null default now()
);

create index if not exists order_lines_order_idx on public.order_lines (order_id);

create table if not exists public.shipments (
  id           uuid primary key default gen_random_uuid(),
  order_id     uuid references public.orders(id),
  client_id    uuid not null references public.clients(id),
  shipped_at   timestamptz,
  carrier      text not null default '',
  tracking     text not null default '',
  created_at   timestamptz not null default now()
);

create table if not exists public.shipment_lines (
  id             uuid primary key default gen_random_uuid(),
  shipment_id    uuid not null references public.shipments(id) on delete cascade,
  order_line_id  uuid references public.order_lines(id),
  product_id     uuid not null references public.products(id),
  lot_id         uuid references public.inventory_lots(id),
  qty            numeric(12,2) not null check (qty > 0),
  created_at     timestamptz not null default now()
);

create table if not exists public.delivery_routes (
  id          uuid primary key default gen_random_uuid(),
  route_date  date not null,
  driver      text not null default '',
  status      text not null default 'planned'
                check (status in ('planned','in_progress','completed')),
  notes       text not null default '',
  created_at  timestamptz not null default now()
);

create table if not exists public.delivery_stops (
  id            uuid primary key default gen_random_uuid(),
  route_id      uuid not null references public.delivery_routes(id) on delete cascade,
  shipment_id   uuid references public.shipments(id),
  client_id     uuid references public.clients(id),
  seq           integer not null default 0,
  status        text not null default 'pending'
                  check (status in ('pending','delivered','failed','returned')),
  delivered_at  timestamptz,
  proof_url     text not null default '',
  driver_notes  text not null default '',
  created_at    timestamptz not null default now()
);

create index if not exists delivery_stops_route_idx on public.delivery_stops (route_id, seq);

create table if not exists public.audit_log (
  id         uuid primary key default gen_random_uuid(),
  entity     text not null,
  entity_id  uuid,
  action     text not null,
  actor      text not null default '',
  detail     jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists audit_log_created_idx on public.audit_log (created_at desc);

-- -------------------------------------------------------------- append-only
create or replace function public.block_chkps_mutation()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'Table % is append-only; corrections must be reversing entries', tg_table_name;
end;
$$;

drop trigger if exists stock_ledger_no_mutation on public.stock_ledger;
create trigger stock_ledger_no_mutation
  before update or delete on public.stock_ledger
  for each row execute function public.block_chkps_mutation();

drop trigger if exists audit_log_no_mutation on public.audit_log;
create trigger audit_log_no_mutation
  before update or delete on public.audit_log
  for each row execute function public.block_chkps_mutation();

-- Auto-log receiving inserts
create or replace function public.log_receiving_event()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.audit_log (entity, entity_id, action, actor, detail)
  values ('receiving_event', new.id, 'received', coalesce(auth.email(),'staff'),
          jsonb_build_object('client_id', new.client_id));
  return new;
end;
$$;

drop trigger if exists receiving_events_audit on public.receiving_events;
create trigger receiving_events_audit
  after insert on public.receiving_events
  for each row execute function public.log_receiving_event();

-- Receiving line -> stock_ledger receive entry + lot upsert
create or replace function public.handle_receiving_line()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_lot uuid;
begin
  -- upsert inventory lot
  insert into public.inventory_lots (client_id, product_id, lot_code, received_at, status)
  values (new.client_id, new.product_id, new.lot_code, now(),
          case when new.condition = 'quarantine' then 'quarantine' else 'open' end)
  on conflict (client_id, lot_code) do update set status = excluded.status
  returning id into v_lot;

  new.lot_id := v_lot;

  insert into public.stock_ledger (client_id, product_id, lot_id, location_id,
                                   txn_type, qty, ref_type, ref_id, actor, note)
  values (new.client_id, new.product_id, v_lot, new.location_id, 'receive',
          new.qty, 'receiving_line', new.id, coalesce(auth.email(),'staff'),
          new.condition);

  return new;
end;
$$;

drop trigger if exists receiving_lines_handle on public.receiving_lines;
create trigger receiving_lines_handle
  before insert on public.receiving_lines
  for each row execute function public.handle_receiving_line();

-- --------------------------------------------------------------- RLS
alter table public.staff_users enable row level security;
alter table public.client_users enable row level security;
alter table public.clients enable row level security;
alter table public.warehouses enable row level security;
alter table public.locations enable row level security;
alter table public.products enable row level security;
alter table public.inventory_lots enable row level security;
alter table public.stock_ledger enable row level security;
alter table public.receiving_events enable row level security;
alter table public.receiving_lines enable row level security;
alter table public.orders enable row level security;
alter table public.order_lines enable row level security;
alter table public.shipments enable row level security;
alter table public.shipment_lines enable row level security;
alter table public.delivery_routes enable row level security;
alter table public.delivery_stops enable row level security;
alter table public.audit_log enable row level security;

-- staff: full read; admins manage staff/client user rows
create policy staff_users_read on public.staff_users
  for select using (public.is_chkps_staff());
create policy staff_users_admin on public.staff_users
  for all using (public.is_chkps_admin()) with check (public.is_chkps_admin());

create policy client_users_read_staff on public.client_users
  for select using (public.is_chkps_staff());
create policy client_users_self on public.client_users
  for select using (user_id = auth.uid());
create policy client_users_admin on public.client_users
  for all using (public.is_chkps_admin()) with check (public.is_chkps_admin());

-- clients: staff read all; client reads own
create policy clients_staff_read on public.clients
  for select using (public.is_chkps_staff());
create policy clients_client_read on public.clients
  for select using (id = public.current_client_id());
create policy clients_admin_write on public.clients
  for all using (public.is_chkps_admin()) with check (public.is_chkps_admin());

-- warehouses/locations: staff read; admin write
create policy warehouses_staff_read on public.warehouses
  for select using (public.is_chkps_staff());
create policy warehouses_admin on public.warehouses
  for all using (public.is_chkps_admin()) with check (public.is_chkps_admin());

create policy locations_staff_read on public.locations
  for select using (public.is_chkps_staff());
create policy locations_admin on public.locations
  for all using (public.is_chkps_admin()) with check (public.is_chkps_admin());

-- products: staff read all; client reads own client's products
create policy products_staff_read on public.products
  for select using (public.is_chkps_staff());
create policy products_client_read on public.products
  for select using (client_id = public.current_client_id());

create policy products_write on public.products
  for all using (public.can_write_chkps()) with check (public.can_write_chkps());

-- inventory_lots
create policy lots_staff_read on public.inventory_lots
  for select using (public.is_chkps_staff());
create policy lots_client_read on public.inventory_lots
  for select using (client_id = public.current_client_id());

-- stock_ledger: read per scope; writes via staff (receive/ship/adjust)
create policy ledger_staff_read on public.stock_ledger
  for select using (public.is_chkps_staff());
create policy ledger_client_read on public.stock_ledger
  for select using (client_id = public.current_client_id());
create policy ledger_staff_write on public.stock_ledger
  for insert with check (public.can_write_chkps());

-- receiving
create policy recv_events_staff on public.receiving_events
  for all using (public.can_write_chkps()) with check (public.can_write_chkps());
create policy recv_events_client on public.receiving_events
  for select using (client_id = public.current_client_id());

create policy recv_lines_staff on public.receiving_lines
  for all using (public.can_write_chkps()) with check (public.can_write_chkps());
create policy recv_lines_client on public.receiving_lines
  for select using (client_id = public.current_client_id());

-- orders: staff full; client reads own + can insert own orders
create policy orders_staff on public.orders
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy orders_client_read on public.orders
  for select using (client_id = public.current_client_id());
create policy orders_client_insert on public.orders
  for insert with check (client_id = public.current_client_id());

create policy order_lines_staff on public.order_lines
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy order_lines_client_read on public.order_lines
  for select using (client_id = public.current_client_id());
create policy order_lines_client_insert on public.order_lines
  for insert with check (client_id = public.current_client_id());

-- shipments
create policy shipments_staff on public.shipments
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy shipments_client_read on public.shipments
  for select using (client_id = public.current_client_id());

create policy shipment_lines_staff on public.shipment_lines
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());

-- delivery routes/stops: staff (+ drivers) read/write; clients read own stops
create policy routes_staff on public.delivery_routes
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());

create policy stops_staff on public.delivery_stops
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy stops_driver_update on public.delivery_stops
  for update using (public.can_drive_chkps()) with check (public.can_drive_chkps());
create policy stops_client_read on public.delivery_stops
  for select using (client_id = public.current_client_id());

-- audit_log: staff read; inserts via triggers (security definer)
create policy audit_staff_read on public.audit_log
  for select using (public.is_chkps_staff());

-- ------------------------------------------------------- least privilege
revoke all on function public.is_chkps_staff() from public, anon;
revoke all on function public.is_chkps_admin() from public, anon;
revoke all on function public.can_write_chkps() from public, anon;
revoke all on function public.can_drive_chkps() from public, anon;
revoke all on function public.current_client_id() from public, anon;
revoke all on function public.is_chkps_client() from public, anon;
revoke all on function public.block_chkps_mutation() from public, anon;
revoke all on function public.log_receiving_event() from public, anon;
revoke all on function public.handle_receiving_line() from public, anon;

grant execute on function public.is_chkps_staff() to anon, authenticated;
grant execute on function public.is_chkps_admin() to anon, authenticated;
grant execute on function public.can_write_chkps() to anon, authenticated;
grant execute on function public.can_drive_chkps() to anon, authenticated;
grant execute on function public.current_client_id() to anon, authenticated;
grant execute on function public.is_chkps_client() to anon, authenticated;

-- --------------------------------------------------------------- grants
-- Supabase roles need table privileges; RLS is the real access boundary.
grant usage on schema public to anon, authenticated, service_role;

-- service role needs table access for edge functions
grant select, insert, update, delete on public.clients to service_role;
grant select, insert, update, delete on public.staff_users to service_role;
grant select, insert, update, delete on public.client_users to service_role;
grant select, insert, update, delete on public.square_connections to service_role;
grant select, insert, update, delete on public.square_item_mappings to service_role;

grant select, insert, update, delete on public.staff_users to authenticated;
grant select on public.staff_users to anon;
grant select, insert, update, delete on public.client_users to authenticated;
grant select, insert, update, delete on public.clients to authenticated;
grant select on public.clients to anon;
grant select, insert, update, delete on public.warehouses to authenticated;
grant select on public.warehouses to anon;
grant select, insert, update, delete on public.locations to authenticated;
grant select on public.locations to anon;
grant select, insert, update, delete on public.products to authenticated;
grant select on public.products to anon;
grant select, insert, update, delete on public.inventory_lots to authenticated;
grant select on public.inventory_lots to anon;
grant select, insert, update, delete on public.stock_ledger to authenticated;
grant select, insert on public.stock_ledger to anon;
grant select, insert, update, delete on public.receiving_events to authenticated;
grant select, insert, update, delete on public.receiving_lines to authenticated;
grant select, insert, update, delete on public.orders to authenticated;
grant select, insert on public.orders to anon;
grant select, insert, update, delete on public.order_lines to authenticated;
grant select, insert on public.order_lines to anon;
grant select, insert, update, delete on public.shipments to authenticated;
grant select on public.shipments to anon;
grant select, insert, update, delete on public.shipment_lines to authenticated;
grant select, insert, update, delete on public.delivery_routes to authenticated;
grant select, insert, update, delete on public.delivery_stops to authenticated;
grant select on public.delivery_stops to anon;
grant select, insert on public.audit_log to authenticated;
