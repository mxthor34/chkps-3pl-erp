-- CHKPS Phase 3: order CSV import, packing, and shipping.

alter table public.orders add column if not exists ship_to_name text not null default '';
alter table public.orders add column if not exists ship_to_address text not null default '';

-- ---------------------------------------------------------------- CSV import
create or replace function public.import_orders_csv(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb;
  v_client_code text;
  v_order_no text;
  v_client_id uuid;
  v_product_id uuid;
  v_sku text;
  v_qty numeric;
  v_date date;
  v_ship_date text;
  v_customer text;
  v_address text;
  v_notes text;
  v_phone text;
  -- grouping
  v_groups jsonb := '{}'::jsonb;
  v_group_key text;
  v_group jsonb;
  v_lines jsonb;
  v_line jsonb;
  v_created int := 0;
  v_skipped int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id uuid;
  v_existing uuid;
  v_all_ok boolean;
  v_group_errors jsonb;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;

  -- Group rows by (client_code, order_no)
  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_client_code := btrim(coalesce(v_row->>'client_code',''));
    v_order_no := btrim(coalesce(v_row->>'order_no',''));
    v_group_key := v_client_code || '||' || v_order_no;
    if not (v_groups ? v_group_key) then
      v_groups := v_groups || jsonb_build_object(v_group_key, jsonb_build_array());
    end if;
    v_groups := jsonb_set(v_groups, array[v_group_key],
                          (v_groups->v_group_key) || jsonb_build_array(v_row));
  end loop;

  -- Process each group
  for v_group_key in select jsonb_object_keys(v_groups) loop
    v_lines := v_groups->v_group_key;
    v_client_code := split_part(v_group_key, '||', 1);
    v_order_no := split_part(v_group_key, '||', 2);

    -- resolve client
    select id into v_client_id from public.clients where code = v_client_code;
    if v_client_id is null then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'client_code', v_client_code, 'order_no', v_order_no, 'error', 'unknown_client'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- dedupe
    select id into v_existing from public.orders where client_id = v_client_id and order_no = v_order_no;
    if v_existing is not null then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'client_code', v_client_code, 'order_no', v_order_no, 'error', 'duplicate_order'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- validate all lines first
    v_all_ok := true;
    v_group_errors := '[]'::jsonb;
    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_sku := btrim(coalesce(v_line->>'sku',''));
      v_qty := null;
      begin
        v_qty := (v_line->>'qty')::numeric;
      exception when others then v_qty := null; end;
      v_ship_date := nullif(btrim(coalesce(v_line->>'requested_ship_date','')), '');
      if v_ship_date is not null then
        begin v_date := v_ship_date::date; exception when others then v_date := null; v_group_errors := v_group_errors || jsonb_build_array('invalid_date'); v_all_ok := false; end;
      end if;
      select id into v_product_id from public.products where client_id = v_client_id and sku = v_sku and active;
      if v_product_id is null then
        v_group_errors := v_group_errors || jsonb_build_array('unknown_sku:' || v_sku);
        v_all_ok := false;
      end if;
      if v_qty is null or v_qty <= 0 then
        v_group_errors := v_group_errors || jsonb_build_array('invalid_qty');
        v_all_ok := false;
      end if;
    end loop;

    if not v_all_ok then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'client_code', v_client_code, 'order_no', v_order_no,
        'error', 'invalid_lines', 'details', v_group_errors));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- take ship-to from first row
    v_line := v_lines->0;
    v_customer := coalesce(v_line->>'customer_name','');
    v_address := coalesce(v_line->>'ship_to_address','');
    v_notes := coalesce(v_line->>'notes','');
    v_phone := coalesce(nullif(v_line->>'contact_phone',''), v_line->>'phone', '');

    -- parse date from first row that has it
    v_date := null;
    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_ship_date := nullif(btrim(coalesce(v_line->>'requested_ship_date','')), '');
      if v_ship_date is not null then
        begin v_date := v_ship_date::date; exception when others then v_date := null; end;
        exit;
      end if;
    end loop;

    -- create order
    insert into public.orders (client_id, order_no, requested_ship_date, source,
                               ship_to_name, ship_to_address, contact_phone, notes)
    values (v_client_id, v_order_no, v_date, 'csv', v_customer, v_address, v_phone, v_notes)
    returning id into v_order_id;

    -- create lines
    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_sku := btrim(coalesce(v_line->>'sku',''));
      v_qty := (v_line->>'qty')::numeric;
      select id into v_product_id from public.products where client_id = v_client_id and sku = v_sku;
      insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes)
      values (v_order_id, v_client_id, v_product_id, v_qty, coalesce(v_line->>'notes',''));
    end loop;

    v_created := v_created + 1;
  end loop;

  return jsonb_build_object(
    'created', v_created,
    'skipped', v_skipped,
    'errors', v_errors
  );
end;
$$;

-- ---------------------------------------------------------------- packing
create or replace function public.pack_order_line(
  p_order_line_id uuid,
  p_qty_packed numeric
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_line public.order_lines;
  v_order_id uuid;
  v_all_packed boolean;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  select * into v_line from public.order_lines where id = p_order_line_id;
  if not found then raise exception 'LINE_NOT_FOUND'; end if;
  if p_qty_packed < 0 or p_qty_packed > v_line.qty_requested then
    raise exception 'INVALID_PACK_QTY';
  end if;

  update public.order_lines
     set qty_packed = p_qty_packed,
         status = case when p_qty_packed >= qty_requested then 'packed' else 'open' end
   where id = p_order_line_id;

  -- update order status if all lines packed
  select order_id into v_order_id from public.order_lines where id = p_order_line_id;
  select bool_and(status = 'packed') into v_all_packed
    from public.order_lines where order_id = v_order_id;
  if v_all_packed then
    update public.orders set status = 'packed', updated_at = now()
     where id = v_order_id and status in ('new','packed');
  else
    update public.orders set status = 'new', updated_at = now()
     where id = v_order_id and status = 'new';
  end if;

  return jsonb_build_object('order_line_id', p_order_line_id, 'qty_packed', p_qty_packed);
end;
$$;

-- ---------------------------------------------------------------- shipping
create or replace function public.ship_order(
  p_order_id uuid,
  p_carrier text,
  p_tracking text,
  p_lines jsonb,
  p_override boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders;
  v_line jsonb;
  v_ol public.order_lines;
  v_shipment_id uuid;
  v_lot_id uuid;
  v_location_id uuid;
  v_qty numeric;
  v_on_hand numeric;
  v_actor text;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;
  select * into v_order from public.orders where id = p_order_id;
  if not found then raise exception 'ORDER_NOT_FOUND'; end if;
  if v_order.status not in ('new', 'packed') then
    raise exception 'ORDER_NOT_SHIPPABLE';
  end if;

  v_actor := coalesce(auth.email(), 'staff');

  insert into public.shipments (order_id, client_id, shipped_at, carrier, tracking)
  values (p_order_id, v_order.client_id, now(), coalesce(p_carrier,''), coalesce(p_tracking,''))
  returning id into v_shipment_id;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    select * into v_ol from public.order_lines where id = (v_line->>'order_line_id')::uuid;
    if not found then raise exception 'ORDER_LINE_NOT_FOUND'; end if;
    -- resolve product from Square mapping if not yet mapped
    if v_ol.product_id is null and v_ol.square_catalog_object_id <> '' then
      select product_id into v_ol.product_id
        from public.square_item_mappings
       where client_id = v_order.client_id
         and square_catalog_object_id = v_ol.square_catalog_object_id;
    end if;
    if v_ol.product_id is null then raise exception 'PRODUCT_NOT_MAPPED'; end if;
    v_qty := (v_line->>'qty')::numeric;
    if v_qty <= 0 then raise exception 'INVALID_SHIP_QTY'; end if;

    v_lot_id := null;
    if v_line ? 'lot_id' and v_line->>'lot_id' is not null and v_line->>'lot_id' <> '' then
      v_lot_id := (v_line->>'lot_id')::uuid;
    else
      -- pick first lot with enough on-hand
      select sl.lot_id into v_lot_id
        from (select lot_id, sum(qty) as oh
              from public.stock_ledger
              where client_id = v_order.client_id and product_id = v_ol.product_id
              group by lot_id
              having sum(qty) >= v_qty
              order by min(created_at)
              limit 1) sl;
    end if;

    if v_lot_id is null and not p_override then raise exception 'INSUFFICIENT_STOCK'; end if;
    if v_lot_id is null and p_override then
      select lot_id into v_lot_id
        from public.stock_ledger
        where client_id = v_order.client_id and product_id = v_ol.product_id
        group by lot_id
        order by min(created_at)
        limit 1;
    end if;
    if v_lot_id is null and not p_override then raise exception 'INSUFFICIENT_STOCK'; end if;

    v_on_hand := public.current_on_hand(v_order.client_id, v_ol.product_id, v_lot_id, null);
    if (not p_override) and v_on_hand < v_qty then raise exception 'INSUFFICIENT_STOCK'; end if;
    if p_override and v_on_hand < v_qty then
      insert into public.audit_log (entity, entity_id, action, actor, detail)
      values ('shipment', v_shipment_id, 'override_insufficient_stock', v_actor,
              jsonb_build_object('order_id', p_order_id, 'product_id', v_ol.product_id,
                                 'lot_id', v_lot_id, 'on_hand', v_on_hand, 'qty', v_qty));
    end if;

    select location_id into v_location_id
      from public.stock_ledger
      where lot_id = v_lot_id and location_id is not null
      order by created_at desc limit 1;

    insert into public.shipment_lines (shipment_id, order_line_id, product_id, lot_id, qty)
    values (v_shipment_id, v_ol.id, v_ol.product_id, v_lot_id, v_qty);

    insert into public.stock_ledger (client_id, product_id, lot_id, location_id, txn_type, qty, ref_type, ref_id, actor, note)
    values (v_order.client_id, v_ol.product_id, v_lot_id, v_location_id, 'ship', -v_qty, 'shipment', v_shipment_id, v_actor, 'order ' || v_order.order_no);

    update public.order_lines
       set qty_packed = greatest(qty_packed, v_qty),
           status = 'shipped'
     where id = v_ol.id;
  end loop;

  -- Do not finalize status here: final 'shipped'/'delivered' is confirmed
  -- later (driver on route, or carrier handoff). Keep order 'packed'.
  update public.orders set status = 'packed', updated_at = now()
   where id = p_order_id and status in ('new', 'packed');

  return jsonb_build_object('shipment_id', v_shipment_id, 'order_id', p_order_id);
end;
$$;

-- least privilege
revoke all on function public.import_orders_csv(jsonb) from public, anon;
revoke all on function public.pack_order_line(uuid, numeric) from public, anon;
revoke all on function public.ship_order(uuid, text, text, jsonb, boolean) from public, anon;
grant execute on function public.import_orders_csv(jsonb) to authenticated;
grant execute on function public.pack_order_line(uuid, numeric) to authenticated;
grant execute on function public.ship_order(uuid, text, text, jsonb, boolean) to authenticated;