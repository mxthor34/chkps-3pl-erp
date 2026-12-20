-- CHKPS Phase 5: client portal order submission.

create or replace function public.submit_portal_order(
  p_requested_ship_date date,
  p_ship_to_name text,
  p_ship_to_address text,
  p_contact_phone text,
  p_lines jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client_id uuid;
  v_order_no text;
  v_order_id uuid;
  v_line jsonb;
  v_product_id uuid;
  v_qty numeric;
begin
  v_client_id := public.current_client_id();
  if v_client_id is null then raise exception 'NOT_A_CLIENT'; end if;

  -- generate an order number
  v_order_no := 'PORTAL-' || to_char(now(), 'YYYYMMDD-HH24MISS');

  insert into public.orders (client_id, order_no, requested_ship_date, source,
                             ship_to_name, ship_to_address, contact_phone, status)
  values (v_client_id, v_order_no, p_requested_ship_date, 'portal',
          coalesce(p_ship_to_name,''), coalesce(p_ship_to_address,''),
          coalesce(p_contact_phone,''), 'new')
  returning id into v_order_id;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_line->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    select id into v_product_id from public.products
      where client_id = v_client_id and sku = (v_line->>'sku') and active;
    if v_product_id is null then raise exception 'UNKNOWN_SKU'; end if;
    insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes)
    values (v_order_id, v_client_id, v_product_id, v_qty, coalesce(v_line->>'notes',''));
  end loop;

  return jsonb_build_object('order_id', v_order_id, 'order_no', v_order_no);
end;
$$;

revoke all on function public.submit_portal_order(date, text, text, text, jsonb) from public, anon;
grant execute on function public.submit_portal_order(date, text, text, text, jsonb) to authenticated;