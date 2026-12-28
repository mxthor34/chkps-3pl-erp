-- CHKPS: manual order entry for staff.
-- Allows staff to create custom orders (not from Square/CSV/portal) so they
-- can be tracked, packed, and added to delivery routes.

create or replace function public.create_manual_order(
  p_client_id uuid,
  p_order_no text,
  p_ship_to_name text default '',
  p_ship_to_address text default '',
  p_contact_phone text default '',
  p_requested_ship_date date default null,
  p_notes text default '',
  p_lines jsonb default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_line jsonb;
  v_product_id uuid;
  v_qty numeric;
  v_existing uuid;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;

  -- validate client exists
  if not exists (select 1 from public.clients where id = p_client_id) then
    raise exception 'UNKNOWN_CLIENT';
  end if;

  -- dedupe
  select id into v_existing from public.orders
    where client_id = p_client_id and order_no = btrim(p_order_no);
  if v_existing is not null then
    raise exception 'DUPLICATE_ORDER';
  end if;

  -- validate all lines first
  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := null;
    begin v_qty := (v_line->>'qty')::numeric; exception when others then v_qty := null; end;
    if v_qty is null or v_qty <= 0 then raise exception 'INVALID_QTY'; end if;
    -- product_id may be provided directly, or resolve by sku
    if v_line ? 'product_id' and (v_line->>'product_id') is not null and (v_line->>'product_id') <> '' then
      select id into v_product_id from public.products
        where id = (v_line->>'product_id')::uuid and client_id = p_client_id and active;
    else
      select id into v_product_id from public.products
        where client_id = p_client_id and sku = btrim(coalesce(v_line->>'sku','')) and active;
    end if;
    if v_product_id is null then raise exception 'UNKNOWN_PRODUCT'; end if;
  end loop;

  -- create order
  insert into public.orders (client_id, order_no, requested_ship_date, source,
                             ship_to_name, ship_to_address, contact_phone, notes, status)
  values (p_client_id, btrim(p_order_no), p_requested_ship_date, 'manual',
          coalesce(p_ship_to_name,''), coalesce(p_ship_to_address,''),
          coalesce(p_contact_phone,''), coalesce(p_notes,''), 'new')
  returning id into v_order_id;

  -- create lines
  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_line->>'qty')::numeric;
    if v_line ? 'product_id' and (v_line->>'product_id') is not null and (v_line->>'product_id') <> '' then
      v_product_id := (v_line->>'product_id')::uuid;
    else
      select id into v_product_id from public.products
        where client_id = p_client_id and sku = btrim(coalesce(v_line->>'sku','')) and active;
    end if;
    insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes)
    values (v_order_id, p_client_id, v_product_id, v_qty, coalesce(v_line->>'notes',''));
  end loop;

  return jsonb_build_object('order_id', v_order_id, 'order_no', btrim(p_order_no));
end;
$$;

revoke all on function public.create_manual_order(uuid, text, text, text, text, date, text, jsonb) from public, anon;
grant execute on function public.create_manual_order(uuid, text, text, text, text, date, text, jsonb) to authenticated;
