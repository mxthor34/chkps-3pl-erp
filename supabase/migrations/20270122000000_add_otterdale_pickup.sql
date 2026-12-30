-- CHKPS: add Otterdale Station Way (Chesterfield VA) as a pickup location.

insert into public.warehouses (name, code, lat, lon, active)
values ('Otterdale Station - Chesterfield VA', 'OTTERDALE', 37.3972772, -77.7087187, true)
on conflict (code) do nothing;
