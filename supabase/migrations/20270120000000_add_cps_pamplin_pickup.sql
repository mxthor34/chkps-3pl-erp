-- CHKPS: add Chickentown Poultry Services (Pamplin VA) as a pickup location.

insert into public.warehouses (name, code, lat, lon, active)
values ('Chickentown Poultry Services - Pamplin VA', 'CPS-PAMPLIN', 37.2632, -78.6656, true)
on conflict (code) do nothing;
