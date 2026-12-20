-- CHKPS Phase 5b: client portal CSV order import.

create or replace function public.submit_portal_orders_csv(p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client_id uuid;
  v_row jsonb;
  v_order_no text;
  v_sku text;
  v_qty numeric;
  v_date date;
  v_ship_date text;
  v_customer text;
  v_address text;
  v_notes text;
  v_phone text;
  v_product_id uuid;
  v_groups jsonb := '{}'::jsonb;
  v_group_key text;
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
  v_client_id := public.current_client_id();
  if v_client_id is null then raise exception 'NOT_A_CLIENT'; end if;

  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_order_no := btrim(coalesce(v_row->>'order_no',''));
    v_group_key := v_order_no;
    if not (v_groups ? v_group_key) then
      v_groups := v_groups || jsonb_build_object(v_group_key, jsonb_build_array());
    end if;
    v_groups := jsonb_set(v_groups, array[v_group_key],
                          (v_groups->v_group_key) || jsonb_build_array(v_row));
  end loop;

  for v_group_key in select jsonb_object_keys(v_groups) loop
    v_lines := v_groups->v_group_key;
    v_order_no := v_group_key;

    if v_order_no = '' then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('order_no','','error','missing_order_no'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    select id into v_existing from public.orders where client_id = v_client_id and order_no = v_order_no;
    if v_existing is not null then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('order_no',v_order_no,'error','duplicate_order'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    v_all_ok := true;
    v_group_errors := '[]'::jsonb;
    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_sku := btrim(coalesce(v_line->>'sku',''));
      v_qty := null;
      begin v_qty := (v_line->>'qty')::numeric; exception when others then v_qty := null; end;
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
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('order_no',v_order_no,'error','invalid_lines','details',v_group_errors));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    v_line := v_lines->0;
    v_customer := coalesce(v_line->>'customer_name','');
    v_address := coalesce(v_line->>'ship_to_address','');
    v_phone := coalesce(nullif(v_line->>'contact_phone',''), v_line->>'phone', '');

    v_date := null;
    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_ship_date := nullif(btrim(coalesce(v_line->>'requested_ship_date','')), '');
      if v_ship_date is not null then
        begin v_date := v_ship_date::date; exception when others then v_date := null; end;
        exit;
      end if;
    end loop;

    insert into public.orders (client_id, order_no, requested_ship_date, source,
                               ship_to_name, ship_to_address, contact_phone, status)
    values (v_client_id, v_order_no, v_date, 'portal', v_customer, v_address, v_phone, 'new')
    returning id into v_order_id;

    for v_line in select * from jsonb_array_elements(v_lines) loop
      v_sku := btrim(coalesce(v_line->>'sku',''));
      v_qty := (v_line->>'qty')::numeric;
      select id into v_product_id from public.products where client_id = v_client_id and sku = v_sku;
      insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes)
      values (v_order_id, v_client_id, v_product_id, v_qty, coalesce(v_line->>'notes',''));
    end loop;

    v_created := v_created + 1;
  end loop;

  return jsonb_build_object('created', v_created, 'skipped', v_skipped, 'errors', v_errors);
end;
$$;

revoke all on function public.submit_portal_orders_csv(jsonb) from public, anon;
grant execute on function public.submit_portal_orders_csv(jsonb) to authenticated;