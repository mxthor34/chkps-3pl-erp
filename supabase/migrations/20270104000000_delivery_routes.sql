-- CHKPS Phase 4: delivery routes, driver check-off, proof, returns.

-- ---------------------------------------------------------------- storage bucket
insert into storage.buckets (id, name, public)
values ('delivery-proofs', 'delivery-proofs', true)
on conflict (id) do nothing;

-- RLS on storage.objects for delivery-proofs
do $$
begin
  if not exists (select 1 from pg_policies where schemaname='storage' and tablename='objects' and policyname='delivery_proofs_read') then
    create policy delivery_proofs_read on storage.objects
      for select using (bucket_id = 'delivery-proofs');
  end if;
  if not exists (select 1 from pg_policies where schemaname='storage' and tablename='objects' and policyname='delivery_proofs_write') then
    create policy delivery_proofs_write on storage.objects
      for insert with check (bucket_id = 'delivery-proofs' and auth.role() = 'authenticated');
  end if;
end $$;

-- ---------------------------------------------------------------- build route
create or replace function public.build_delivery_route(
  p_route_date date,
  p_driver text,
  p_shipment_ids jsonb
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

  insert into public.delivery_routes (route_date, driver, status)
  values (p_route_date, coalesce(p_driver,''), 'planned')
  returning id into v_route_id;

  for v_sid in select (value)::uuid from jsonb_array_elements_text(p_shipment_ids) loop
    select client_id into v_client_id from public.shipments where id = v_sid;
    v_seq := v_seq + 1;
    insert into public.delivery_stops (route_id, shipment_id, client_id, seq, status)
    values (v_route_id, v_sid, v_client_id, v_seq, 'pending');
  end loop;

  return jsonb_build_object('route_id', v_route_id, 'stops', v_seq);
end;
$$;

-- ---------------------------------------------------------------- mark stop
create or replace function public.mark_delivery_stop(
  p_stop_id uuid,
  p_status text,
  p_proof_url text,
  p_driver_notes text,
  p_driver text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stop public.delivery_stops;
  v_shipment public.shipments;
  v_sl record;
  v_actor text;
begin
  if not (public.is_chkps_staff() or public.can_drive_chkps()) then raise exception 'NOT_AUTHORIZED'; end if;
  if p_status not in ('delivered','shipped','failed','returned') then raise exception 'INVALID_STATUS'; end if;

  select * into v_stop from public.delivery_stops where id = p_stop_id;
  if not found then raise exception 'STOP_NOT_FOUND'; end if;

  v_actor := coalesce(nullif(p_driver,''), auth.email(), 'driver');

  update public.delivery_stops
     set status = p_status,
         delivered_at = case when p_status = 'delivered' then now() else delivered_at end,
         proof_url = coalesce(p_proof_url, proof_url),
         driver_notes = coalesce(p_driver_notes, driver_notes)
   where id = p_stop_id;

  -- On failed/returned, reverse the shipment (return to stock)
  if p_status in ('failed','returned') and v_stop.shipment_id is not null then
    select * into v_shipment from public.shipments where id = v_stop.shipment_id;
    for v_sl in select product_id, lot_id, qty from public.shipment_lines where shipment_id = v_stop.shipment_id loop
      insert into public.stock_ledger (client_id, product_id, lot_id, txn_type, qty, ref_type, ref_id, actor, note)
      values (v_shipment.client_id, v_sl.product_id, v_sl.lot_id, 'return',
              v_sl.qty, 'delivery_stop', p_stop_id, v_actor,
              'returned: ' || p_status);
    end loop;
  end if;

  -- On delivered, mark shipment/order delivered
  if p_status = 'delivered' and v_stop.shipment_id is not null then
    update public.shipments set shipped_at = coalesce(shipped_at, now()) where id = v_stop.shipment_id;
    update public.orders set status = 'delivered', updated_at = now()
     where id = (select order_id from public.shipments where id = v_stop.shipment_id)
       and status in ('new', 'packed');
  end if;

  -- On shipped (carrier handoff), mark order shipped
  if p_status = 'shipped' and v_stop.shipment_id is not null then
    update public.shipments set shipped_at = coalesce(shipped_at, now()),
                                carrier = coalesce(nullif(p_driver_notes,''), carrier)
      where id = v_stop.shipment_id;
    update public.orders set status = 'shipped', updated_at = now()
     where id = (select order_id from public.shipments where id = v_stop.shipment_id)
       and status in ('new', 'packed');
  end if;

  return jsonb_build_object('stop_id', p_stop_id, 'status', p_status);
end;
$$;

-- ---------------------------------------------------------------- route status
create or replace function public.complete_delivery_route(p_route_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  update public.delivery_routes set status = 'completed' where id = p_route_id;
  return jsonb_build_object('route_id', p_route_id, 'status', 'completed');
end;
$$;

revoke all on function public.build_delivery_route(date, text, jsonb) from public, anon;
revoke all on function public.mark_delivery_stop(uuid, text, text, text, text) from public, anon;
revoke all on function public.complete_delivery_route(uuid) from public, anon;
grant execute on function public.build_delivery_route(date, text, jsonb) to authenticated;
grant execute on function public.mark_delivery_stop(uuid, text, text, text, text) to authenticated;
grant execute on function public.complete_delivery_route(uuid) to authenticated;