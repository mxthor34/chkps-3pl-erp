-- CHKPS: store total route mileage on delivery_routes.

alter table public.delivery_routes
  add column if not exists total_distance_m numeric(10,2);

-- Update build_delivery_route to accept total distance.
create or replace function public.build_delivery_route(
  p_route_date date,
  p_driver text,
  p_shipment_ids jsonb,
  p_pickup_warehouse_id uuid default null,
  p_total_distance_m numeric default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_route_id uuid;
  v_sid uuid;
  v_seq int := 0;
  v_client_id uuid;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;

  insert into public.delivery_routes (route_date, driver, status, pickup_warehouse_id, total_distance_m)
  values (p_route_date, coalesce(p_driver,''), 'planned', p_pickup_warehouse_id, p_total_distance_m)
  returning id into v_route_id;

  for v_sid in select (value)::uuid from jsonb_array_elements_text(p_shipment_ids) loop
    select client_id into v_client_id from public.shipments where id = v_sid;
    v_seq := v_seq + 1;
    insert into public.delivery_stops (route_id, shipment_id, client_id, seq, status)
    values (v_route_id, v_sid, v_client_id, v_seq, 'pending');
  end loop;

  return jsonb_build_object('route_id', v_route_id, 'stops', v_seq, 'total_distance_m', p_total_distance_m);
end;
$$;

revoke all on function public.build_delivery_route(date, text, jsonb, uuid, numeric) from public, anon;
grant execute on function public.build_delivery_route(date, text, jsonb, uuid, numeric) to authenticated;