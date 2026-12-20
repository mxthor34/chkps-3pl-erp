-- CHKPS: add contact phone to orders (from CSV).

alter table public.orders add column if not exists contact_phone text not null default '';