-- Seed data for CHKPS - 3PL ERP (dev/demo).
-- Apply after 20270101000000_create_chkps_core.sql.

insert into public.warehouses (name, code) values ('Richmond VA Hub','RCH') on conflict (code) do nothing;

insert into public.locations (warehouse_id, code, name)
select w.id, 'RCV', 'Receiving dock' from public.warehouses w where w.code='RCH'
on conflict (warehouse_id, code) do nothing;

insert into public.clients (name, code, contact, email) values
  ('Acme Foods LLC','ACME','Jane Doe','orders@acmefoods.example')
on conflict (code) do nothing;

insert into public.products (client_id, sku, name)
select c.id, 'ACME-CHKN-BRST', 'Chicken Breast 10lb' from public.clients c where c.code='ACME'
on conflict (client_id, sku) do nothing;
insert into public.products (client_id, sku, name)
select c.id, 'ACME-TURK-GRND', 'Ground Turkey 5lb' from public.clients c where c.code='ACME'
on conflict (client_id, sku) do nothing;
