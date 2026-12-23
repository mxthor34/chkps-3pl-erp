-- CHKPS: add inventory_location_id to square_connections for Option A (push inventory to Square).

alter table public.square_connections
  add column if not exists inventory_location_id text not null default '';

-- RPC to set the inventory location for a connection.
create or replace function public.set_square_inventory_location(
  p_connection_id uuid,
  p_inventory_location_id text
) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  update public.square_connections
     set inventory_location_id = coalesce(p_inventory_location_id, ''),
         updated_at = now()
   where id = p_connection_id;
end;
$$;

revoke all on function public.set_square_inventory_location(uuid, text) from public, anon;
grant execute on function public.set_square_inventory_location(uuid, text) to authenticated;