-- CHKPS Phase A/B: Square OAuth connections, item mapping, idempotent order sync.

-- ---------------------------------------------------------------- external refs on orders
alter table public.orders add column if not exists external_source text not null default '';
alter table public.orders add column if not exists external_id text not null default '';
create unique index if not exists orders_external_ref_unique
  on public.orders (client_id, external_source, external_id)
  where external_source <> '' and external_id <> '';

-- ---------------------------------------------------------------- square connections
create table if not exists public.square_connections (
  id                    uuid primary key default gen_random_uuid(),
  client_id             uuid not null references public.clients(id) on delete cascade,
  merchant_id           text not null,
  location_id           text not null,
  access_token_secret   uuid references vault.secrets(id),
  refresh_token_secret  uuid references vault.secrets(id),
  token_expires_at      timestamptz,
  scopes                text not null default '',
  active                boolean not null default true,
  last_sync_at          timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  unique (client_id, merchant_id, location_id)
);

alter table public.square_connections enable row level security;
create policy square_conn_staff on public.square_connections
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy square_conn_client_read on public.square_connections
  for select using (client_id = public.current_client_id());
grant select, insert, update, delete on public.square_connections to authenticated, service_role;

-- ---------------------------------------------------------------- item mappings
create table if not exists public.square_item_mappings (
  id                       uuid primary key default gen_random_uuid(),
  client_id                uuid not null references public.clients(id) on delete cascade,
  square_catalog_object_id text not null,
  square_item_name         text not null default '',
  product_id               uuid references public.products(id),
  status                   text not null default 'unmapped'
                             check (status in ('mapped','unmapped','review')),
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (client_id, square_catalog_object_id)
);

alter table public.square_item_mappings enable row level security;
create policy square_map_staff on public.square_item_mappings
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy square_map_client_read on public.square_item_mappings
  for select using (client_id = public.current_client_id());
grant select, insert, update, delete on public.square_item_mappings to authenticated, service_role;

-- ---------------------------------------------------------------- sync log
create table if not exists public.square_sync_log (
  id            uuid primary key default gen_random_uuid(),
  connection_id uuid not null references public.square_connections(id) on delete cascade,
  client_id     uuid not null references public.clients(id),
  started_at    timestamptz not null default now(),
  finished_at   timestamptz,
  status        text not null default 'running' check (status in ('running','success','error')),
  orders_found  int not null default 0,
  orders_created int not null default 0,
  orders_updated int not null default 0,
  unmapped_items int not null default 0,
  error_detail  text not null default '',
  created_at    timestamptz not null default now()
);

alter table public.square_sync_log enable row level security;
create policy square_log_staff on public.square_sync_log
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
grant select, insert, update on public.square_sync_log to authenticated;

-- ---------------------------------------------------------------- unmapped view
create or replace view public.square_unmapped_items with (security_invoker = true) as
select m.id, m.client_id, c.name as client_name, m.square_catalog_object_id,
       m.square_item_name, m.status, m.created_at
from public.square_item_mappings m
join public.clients c on c.id = m.client_id
where m.status in ('unmapped','review') or m.product_id is null;

-- ---------------------------------------------------------------- RPCs (service role)
-- Upsert a connection, storing tokens in Vault.
create or replace function public.upsert_square_connection(
  p_client_id uuid,
  p_merchant_id text,
  p_location_id text,
  p_access_token text,
  p_refresh_token text,
  p_expires_at timestamptz,
  p_scopes text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing public.square_connections;
  v_access_secret uuid;
  v_refresh_secret uuid;
  v_conn_id uuid;
  v_access_name text;
  v_refresh_name text;
begin
  v_access_name := 'sq_access_' || p_client_id::text || '_' || p_location_id;
  v_refresh_name := 'sq_refresh_' || p_client_id::text || '_' || p_location_id;

  -- check for existing connection
  select * into v_existing from public.square_connections
   where client_id = p_client_id and merchant_id = p_merchant_id and location_id = p_location_id;

  if found then
    -- update existing secrets in place
    if v_existing.access_token_secret is not null then
      perform vault.update_secret(v_existing.access_token_secret, p_access_token, v_access_name, 'Square access token');
      v_access_secret := v_existing.access_token_secret;
    else
      v_access_secret := vault.create_secret(p_access_token, v_access_name, 'Square access token');
    end if;
    if p_refresh_token is not null and p_refresh_token <> '' then
      if v_existing.refresh_token_secret is not null then
        perform vault.update_secret(v_existing.refresh_token_secret, p_refresh_token, v_refresh_name, 'Square refresh token');
        v_refresh_secret := v_existing.refresh_token_secret;
      else
        v_refresh_secret := vault.create_secret(p_refresh_token, v_refresh_name, 'Square refresh token');
      end if;
    else
      v_refresh_secret := v_existing.refresh_token_secret;
    end if;

    update public.square_connections set
      access_token_secret = v_access_secret,
      refresh_token_secret = v_refresh_secret,
      token_expires_at = p_expires_at,
      scopes = coalesce(p_scopes,''),
      active = true,
      updated_at = now()
    where id = v_existing.id
    returning id into v_conn_id;
  else
    -- new connection: create secrets
    v_access_secret := vault.create_secret(p_access_token, v_access_name, 'Square access token');
    if p_refresh_token is not null and p_refresh_token <> '' then
      v_refresh_secret := vault.create_secret(p_refresh_token, v_refresh_name, 'Square refresh token');
    end if;

    insert into public.square_connections (client_id, merchant_id, location_id,
                                           access_token_secret, refresh_token_secret,
                                           token_expires_at, scopes, active, updated_at)
    values (p_client_id, p_merchant_id, p_location_id, v_access_secret, v_refresh_secret,
            p_expires_at, coalesce(p_scopes,''), true, now())
    returning id into v_conn_id;
  end if;

  return v_conn_id;
end;
$$;

-- Get a connection with decrypted tokens (service role only).
create or replace function public.get_square_connection(p_connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conn public.square_connections;
  v_access text;
  v_refresh text;
begin
  select * into v_conn from public.square_connections where id = p_connection_id and active;
  if not found then raise exception 'CONNECTION_NOT_FOUND'; end if;

  select decrypted_secret into v_access from vault.decrypted_secrets where id = v_conn.access_token_secret;
  if v_conn.refresh_token_secret is not null then
    select decrypted_secret into v_refresh from vault.decrypted_secrets where id = v_conn.refresh_token_secret;
  end if;

  return jsonb_build_object(
    'id', v_conn.id,
    'client_id', v_conn.client_id,
    'merchant_id', v_conn.merchant_id,
    'location_id', v_conn.location_id,
    'access_token', v_access,
    'refresh_token', v_refresh,
    'token_expires_at', v_conn.token_expires_at,
    'last_sync_at', v_conn.last_sync_at
  );
end;
$$;

-- List active connections (service role only).
create or replace function public.list_square_connections()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id, 'client_id', c.client_id, 'merchant_id', c.merchant_id,
    'location_id', c.location_id, 'inventory_location_id', c.inventory_location_id,
    'last_sync_at', c.last_sync_at,
    'active', c.active, 'client_name', cl.name
  ) order by c.created_at), '[]'::jsonb) into v_result
  from public.square_connections c
  join public.clients cl on cl.id = c.client_id
  where c.active;
  return v_result;
end;
$$;

-- Update last_sync_at after a successful sync.
create or replace function public.update_square_last_sync(p_connection_id uuid, p_last_sync_at timestamptz)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.square_connections set last_sync_at = p_last_sync_at, updated_at = now()
   where id = p_connection_id;
end;
$$;

-- Idempotent import of a Square order. Returns 'created' or 'skipped'.
create or replace function public.import_square_order(
  p_connection_id uuid,
  p_client_id uuid,
  p_square_order_id text,
  p_created_at timestamptz,
  p_state text,
  p_customer_name text,
  p_ship_to_address text,
  p_contact_phone text,
  p_lines jsonb  -- [{square_catalog_object_id, square_item_name, qty, unit_price}]
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing uuid;
  v_order_id uuid;
  v_order_no text;
  v_line jsonb;
  v_mapping public.square_item_mappings;
  v_cat_id text;
  v_item_name text;
  v_sku text;
  v_product_id uuid;
  v_unmapped int := 0;
  v_created bool := false;
begin
  -- dedupe
  select id into v_existing from public.orders
   where client_id = p_client_id and external_source = 'square' and external_id = p_square_order_id;
  if v_existing is not null then
    return jsonb_build_object('status','skipped','order_id',v_existing);
  end if;

  v_order_no := 'SQ-' || p_square_order_id;

  insert into public.orders (client_id, order_no, requested_ship_date, source,
                             ship_to_name, ship_to_address, contact_phone,
                             external_source, external_id, status)
  values (p_client_id, v_order_no, p_created_at::date, 'square',
          coalesce(p_customer_name,''), coalesce(p_ship_to_address,''),
          coalesce(p_contact_phone,''), 'square', p_square_order_id, 'new')
  returning id into v_order_id;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_cat_id := coalesce(nullif(btrim(v_line->>'square_catalog_object_id'), ''), '');
    v_item_name := coalesce(nullif(btrim(v_line->>'square_item_name'), ''), 'Square Item');
    -- append variation name (flavor) if present and different
    if nullif(btrim(v_line->>'square_variation_name'), '') is not null
       and btrim(v_line->>'square_variation_name') <> v_item_name then
      v_item_name := v_item_name || ' - ' || btrim(v_line->>'square_variation_name');
    end if;

    -- Auto-create a CHKPS product for this Square item if not already mapped.
    -- Each client gets their own SKU set (items are not interchangeable).
    if v_cat_id <> '' then
      select * into v_mapping from public.square_item_mappings
       where client_id = p_client_id and square_catalog_object_id = v_cat_id;

      if v_mapping is null then
        -- generate a unique SKU for this client+square item
        v_sku := 'SQ-' || v_cat_id;
        -- ensure uniqueness within client
        if exists (select 1 from public.products where client_id = p_client_id and sku = v_sku) then
          v_sku := 'SQ-' || v_cat_id || '-' || substr(md5(random()::text), 1, 6);
        end if;

        insert into public.products (client_id, sku, name)
        values (p_client_id, v_sku, v_item_name)
        on conflict (client_id, sku) do nothing;

        select id into v_product_id from public.products
         where client_id = p_client_id and sku = v_sku;

        insert into public.square_item_mappings (client_id, square_catalog_object_id, square_item_name, product_id, status)
        values (p_client_id, v_cat_id, v_item_name, v_product_id, 'mapped')
        on conflict (client_id, square_catalog_object_id) do update set
          square_item_name = excluded.square_item_name,
          product_id = coalesce(public.square_item_mappings.product_id, excluded.product_id),
          status = 'mapped',
          updated_at = now();

        select * into v_mapping from public.square_item_mappings
         where client_id = p_client_id and square_catalog_object_id = v_cat_id;
      elsif v_mapping.product_id is null then
        -- mapping exists but no product yet; create one
        v_sku := 'SQ-' || v_cat_id;
        if exists (select 1 from public.products where client_id = p_client_id and sku = v_sku) then
          v_sku := 'SQ-' || v_cat_id || '-' || substr(md5(random()::text), 1, 6);
        end if;
        insert into public.products (client_id, sku, name)
        values (p_client_id, v_sku, v_item_name)
        on conflict (client_id, sku) do nothing;
        select id into v_product_id from public.products
         where client_id = p_client_id and sku = v_sku;
        update public.square_item_mappings
           set product_id = v_product_id, status = 'mapped', square_item_name = v_item_name, updated_at = now()
         where id = v_mapping.id;
        select * into v_mapping from public.square_item_mappings
         where client_id = p_client_id and square_catalog_object_id = v_cat_id;
      else
        -- already mapped; update name if changed
        update public.square_item_mappings set square_item_name = v_item_name, updated_at = now()
         where id = v_mapping.id;
      end if;
    else
      -- no catalog id (custom amount / manual item): create a generic product
      v_sku := 'SQ-CUSTOM-' || substr(md5(random()::text), 1, 8);
      insert into public.products (client_id, sku, name)
      values (p_client_id, v_sku, v_item_name)
      on conflict (client_id, sku) do nothing;
      select id into v_product_id from public.products
       where client_id = p_client_id and sku = v_sku;
      v_mapping := null;
    end if;

    insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes, square_catalog_object_id)
    values (v_order_id, p_client_id,
            case when v_mapping is not null then v_mapping.product_id
                 else v_product_id end,
            (v_line->>'qty')::numeric, coalesce(v_line->>'square_item_name','') || CASE WHEN nullif(btrim(v_line->>'square_variation_name'),'') IS NOT NULL THEN ' (' || btrim(v_line->>'square_variation_name') || ')' ELSE '' END,
            v_cat_id);
  end loop;

  return jsonb_build_object('status','created','order_id',v_order_id,'unmapped',v_unmapped);
end;
$$;

-- least privilege: service role only for token-bearing RPCs
revoke all on function public.upsert_square_connection(uuid,text,text,text,text,timestamptz,text) from public, anon, authenticated;
revoke all on function public.get_square_connection(uuid) from public, anon, authenticated;
revoke all on function public.list_square_connections() from public, anon, authenticated;
revoke all on function public.update_square_last_sync(uuid,timestamptz) from public, anon, authenticated;
grant execute on function public.upsert_square_connection(uuid,text,text,text,text,timestamptz,text) to service_role;
grant execute on function public.get_square_connection(uuid) to service_role;
grant execute on function public.list_square_connections() to service_role;
grant execute on function public.update_square_last_sync(uuid,timestamptz) to service_role;

-- import_square_order: callable by service role (sync script) and staff (manual)
revoke all on function public.import_square_order(uuid,uuid,text,timestamptz,text,text,text,text,jsonb) from public, anon;
grant execute on function public.import_square_order(uuid,uuid,text,timestamptz,text,text,text,text,jsonb) to authenticated, service_role;