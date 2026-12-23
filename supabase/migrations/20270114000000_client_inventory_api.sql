-- CHKPS Phase C: client-facing inventory API keys.

create table if not exists public.client_api_keys (
  id          uuid primary key default gen_random_uuid(),
  client_id   uuid not null references public.clients(id) on delete cascade,
  key_hash    text not null unique,
  name        text not null default 'default',
  active      boolean not null default true,
  last_used_at timestamptz,
  created_at  timestamptz not null default now()
);

alter table public.client_api_keys enable row level security;
create policy api_keys_staff on public.client_api_keys
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
grant select, insert, update, delete on public.client_api_keys to authenticated;
-- service role needs read access for the inventory edge function
grant select on public.inventory_on_hand to service_role;
grant select on public.stock_ledger to service_role;
grant select on public.products to service_role;
grant select on public.clients to service_role;
grant select on public.inventory_lots to service_role;
grant select on public.locations to service_role;

-- Generate a new API key for a client. Returns the raw key (shown once).
create or replace function public.create_client_api_key(
  p_client_id uuid,
  p_name text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_raw text;
  v_hash text;
  v_id uuid;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  -- generate a random 32-char key
  v_raw := encode(extensions.gen_random_bytes(24), 'base64');
  v_raw := replace(replace(replace(v_raw, '+', '-'), '/', '_'), '=', '');
  v_hash := encode(extensions.digest(v_raw, 'sha256'), 'hex');
  insert into public.client_api_keys (client_id, key_hash, name)
  values (p_client_id, v_hash, coalesce(p_name, 'default'))
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'api_key', v_raw, 'name', coalesce(p_name, 'default'));
end;
$$;

-- Verify a raw API key and return the client_id. Updates last_used_at.
create or replace function public.verify_client_api_key(p_raw_key text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
  v_client_id uuid;
  v_key_id uuid;
begin
  v_hash := encode(extensions.digest(p_raw_key, 'sha256'), 'hex');
  select client_id, id into v_client_id, v_key_id
    from public.client_api_keys
   where key_hash = v_hash and active;
  if v_client_id is null then return null; end if;
  update public.client_api_keys set last_used_at = now() where id = v_key_id;
  return v_client_id;
end;
$$;

-- Revoke an API key.
create or replace function public.revoke_client_api_key(p_key_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  update public.client_api_keys set active = false where id = p_key_id;
end;
$$;

revoke all on function public.create_client_api_key(uuid, text) from public, anon;
revoke all on function public.verify_client_api_key(text) from public, anon;
revoke all on function public.revoke_client_api_key(uuid) from public, anon;
grant execute on function public.create_client_api_key(uuid, text) to authenticated;
grant execute on function public.verify_client_api_key(text) to service_role;
grant execute on function public.revoke_client_api_key(uuid) to authenticated;