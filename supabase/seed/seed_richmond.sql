-- Seed: Richmond VA test data with real-ish coordinates for route optimization testing.
-- Safe to re-run (uses ON CONFLICT where possible).

-- Warehouse + location
insert into public.warehouses (name, code) values ('Richmond VA Hub (100 S Providence Rd)','RCH') on conflict (code) do nothing;
update public.warehouses set lat=37.4818139, lon=-77.5587214 where code='RCH' and lat is null;
insert into public.locations (warehouse_id, code, name)
select w.id, 'RCV', 'Receiving dock' from public.warehouses w where w.code='RCH'
on conflict (warehouse_id, code) do nothing;

-- Clients
insert into public.clients (name, code, contact, email) values
  ('Acme Foods LLC','ACME','Jane Doe','orders@acmefoods.example'),
  ('Maranatha Distribution','MARA','John Smith','orders@maranatha.example'),
  ('Southside Cold Storage','SOUTH','Mary Lee','orders@southside.example')
on conflict (code) do nothing;

-- Products
insert into public.products (client_id, sku, name)
select c.id, 'ACME-CHKN-BRST', 'Chicken Breast 10lb' from public.clients c where c.code='ACME'
on conflict (client_id, sku) do nothing;
insert into public.products (client_id, sku, name)
select c.id, 'ACME-TURK-GRND', 'Ground Turkey 5lb' from public.clients c where c.code='ACME'
on conflict (client_id, sku) do nothing;
insert into public.products (client_id, sku, name)
select c.id, 'MARA-BEEF-GRND', 'Ground Beef 5lb' from public.clients c where c.code='MARA'
on conflict (client_id, sku) do nothing;
insert into public.products (client_id, sku, name)
select c.id, 'SOUTH-ICE-CREAM', 'Ice Cream 3gal' from public.clients c where c.code='SOUTH'
on conflict (client_id, sku) do nothing;

-- Receive inventory (idempotent-ish: only if no ledger rows yet for these products)
do $$
declare
  c_acme uuid; c_mara uuid; c_south uuid;
  p1 uuid; p2 uuid; p3 uuid; p4 uuid;
  w uuid; l uuid;
  ev uuid;
begin
  select id into c_acme from public.clients where code='ACME';
  select id into c_mara from public.clients where code='MARA';
  select id into c_south from public.clients where code='SOUTH';
  select id into p1 from public.products where client_id=c_acme and sku='ACME-CHKN-BRST';
  select id into p2 from public.products where client_id=c_acme and sku='ACME-TURK-GRND';
  select id into p3 from public.products where client_id=c_mara and sku='MARA-BEEF-GRND';
  select id into p4 from public.products where client_id=c_south and sku='SOUTH-ICE-CREAM';
  select id into w from public.warehouses where code='RCH';
  select id into l from public.locations where warehouse_id=w and code='RCV';

  -- only seed if no receiving events exist
  if not exists (select 1 from public.receiving_events where client_id in (c_acme,c_mara,c_south)) then
    -- ACME receive
    insert into public.receiving_events (client_id, warehouse_id, received_by) values (c_acme, w, 'seed') returning id into ev;
    insert into public.receiving_lines (event_id, client_id, product_id, lot_code, location_id, qty, condition) values (ev, c_acme, p1, 'LOT-ACME-1', l, 200, 'good');
    insert into public.receiving_lines (event_id, client_id, product_id, lot_code, location_id, qty, condition) values (ev, c_acme, p2, 'LOT-ACME-2', l, 100, 'good');
    -- MARA receive
    insert into public.receiving_events (client_id, warehouse_id, received_by) values (c_mara, w, 'seed') returning id into ev;
    insert into public.receiving_lines (event_id, client_id, product_id, lot_code, location_id, qty, condition) values (ev, c_mara, p3, 'LOT-MARA-1', l, 150, 'good');
    -- SOUTH receive
    insert into public.receiving_events (client_id, warehouse_id, received_by) values (c_south, w, 'seed') returning id into ev;
    insert into public.receiving_lines (event_id, client_id, product_id, lot_code, location_id, qty, condition) values (ev, c_south, p4, 'LOT-SOUTH-1', l, 80, 'good');
  end if;
end $$;

-- Orders with real Richmond-area ship-to addresses + coords
-- (insert only if not already present)
insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-1', '2027-03-25', 'csv', 'Maranatha Warehouse', '2800 Chamberlayne Ave, Richmond, VA 23222', '804-555-0101', 'new', 37.5720, -77.4320
from public.clients c where c.code='ACME'
and not exists (select 1 from public.orders where order_no='ORD-RVA-1');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-2', '2027-03-25', 'csv', 'Acme Distribution', '4000 Williamsburg Rd, Richmond, VA 23231', '804-555-0102', 'new', 37.5120, -77.3810
from public.clients c where c.code='ACME'
and not exists (select 1 from public.orders where order_no='ORD-RVA-2');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-3', '2027-03-26', 'csv', 'Short Pump Market', '12000 West Broad St, Richmond, VA 23233', '804-555-0103', 'new', 37.6480, -77.5950
from public.clients c where c.code='MARA'
and not exists (select 1 from public.orders where order_no='ORD-RVA-3');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-4', '2027-03-26', 'csv', 'Southside Foods', '8500 Midlothian Tpke, Richmond, VA 23235', '804-555-0104', 'new', 37.5060, -77.5560
from public.clients c where c.code='SOUTH'
and not exists (select 1 from public.orders where order_no='ORD-RVA-4');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-5', '2027-03-27', 'csv', 'Mechanicsville Cold Storage', '7200 Mechanicsville Tpke, Mechanicsville, VA 23111', '804-555-0105', 'new', 37.6080, -77.3710
from public.clients c where c.code='MARA'
and not exists (select 1 from public.orders where order_no='ORD-RVA-5');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-6', '2027-03-27', 'csv', 'Carytown Market', '3100 W Cary St, Richmond, VA 23221', '804-555-0106', 'new', 37.5550, -77.4950
from public.clients c where c.code='ACME'
and not exists (select 1 from public.orders where order_no='ORD-RVA-6');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-7', '2027-03-28', 'csv', 'Chesterfield Depot', '10000 Iron Bridge Rd, Chester, VA 23831', '804-555-0107', 'new', 37.3670, -77.5060
from public.clients c where c.code='SOUTH'
and not exists (select 1 from public.orders where order_no='ORD-RVA-7');

insert into public.orders (client_id, order_no, requested_ship_date, source, ship_to_name, ship_to_address, contact_phone, status, ship_to_lat, ship_to_lon)
select c.id, 'ORD-RVA-8', '2027-03-28', 'csv', 'Henrico East', '5000 Nine Mile Rd, Richmond, VA 23223', '804-555-0108', 'new', 37.5300, -77.3300
from public.clients c where c.code='ACME'
and not exists (select 1 from public.orders where order_no='ORD-RVA-8');

-- Order lines
do $$
declare
  o uuid; c uuid; p uuid;
begin
  -- ORD-RVA-1: ACME chicken
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-1';
  select id into p from public.products where client_id=c and sku='ACME-CHKN-BRST';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 25);
  end if;

  -- ORD-RVA-2
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-2';
  select id into p from public.products where client_id=c and sku='ACME-TURK-GRND';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 10);
  end if;

  -- ORD-RVA-3: MARA beef
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-3';
  select id into p from public.products where client_id=c and sku='MARA-BEEF-GRND';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 20);
  end if;

  -- ORD-RVA-4: SOUTH ice cream
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-4';
  select id into p from public.products where client_id=c and sku='SOUTH-ICE-CREAM';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 15);
  end if;

  -- ORD-RVA-5: MARA beef
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-5';
  select id into p from public.products where client_id=c and sku='MARA-BEEF-GRND';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 30);
  end if;

  -- ORD-RVA-6: ACME chicken
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-6';
  select id into p from public.products where client_id=c and sku='ACME-CHKN-BRST';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 12);
  end if;

  -- ORD-RVA-7: SOUTH ice cream
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-7';
  select id into p from public.products where client_id=c and sku='SOUTH-ICE-CREAM';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 10);
  end if;

  -- ORD-RVA-8: ACME turkey
  select id, client_id into o, c from public.orders where order_no='ORD-RVA-8';
  select id into p from public.products where client_id=c and sku='ACME-TURK-GRND';
  if not exists (select 1 from public.order_lines where order_id=o) then
    insert into public.order_lines (order_id, client_id, product_id, qty_requested) values (o, c, p, 8);
  end if;
end $$;