-- CHKPS: add fulfillment_type to import_square_order for Square sync classification.

create or replace function public.import_square_order(
  p_connection_id uuid,
  p_client_id uuid,
  p_square_order_id text,
  p_created_at timestamptz,
  p_state text,
  p_customer_name text,
  p_ship_to_address text,
  p_contact_phone text,
  p_fulfillment_type text default 'delivery',
  p_lines jsonb default '[]'::jsonb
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
  v_ftype text;
begin
  v_ftype := coalesce(nullif(btrim(p_fulfillment_type),''), 'delivery');
  if v_ftype not in ('delivery','shipping') then v_ftype := 'delivery'; end if;

  -- dedupe
  select id into v_existing from public.orders
   where client_id = p_client_id and external_source = 'square' and external_id = p_square_order_id;
  if v_existing is not null then
    return jsonb_build_object('status','skipped','order_id',v_existing);
  end if;

  v_order_no := 'SQ-' || p_square_order_id;

  insert into public.orders (client_id, order_no, requested_ship_date, source,
                             ship_to_name, ship_to_address, contact_phone,
                             external_source, external_id, status, fulfillment_type)
  values (p_client_id, v_order_no, p_created_at::date, 'square',
          coalesce(p_customer_name,''), coalesce(p_ship_to_address,''),
          coalesce(p_contact_phone,''), 'square', p_square_order_id, 'new', v_ftype)
  returning id into v_order_id;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_cat_id := coalesce(nullif(btrim(v_line->>'square_catalog_object_id'), ''), '');
    v_item_name := coalesce(nullif(btrim(v_line->>'square_item_name'), ''), 'Square Item');
    if nullif(btrim(v_line->>'square_variation_name'), '') is not null
       and btrim(v_line->>'square_variation_name') <> v_item_name then
      v_item_name := v_item_name || ' - ' || btrim(v_line->>'square_variation_name');
    end if;

    if v_cat_id <> '' then
      select * into v_mapping from public.square_item_mappings
       where client_id = p_client_id and square_catalog_object_id = v_cat_id;

      if v_mapping is null then
        v_sku := 'SQ-' || v_cat_id;
        if exists (select 1 from public.products where client_id = p_client_id and sku = v_sku) then
          v_sku := 'SQ-' || v_cat_id || '-' || substr(md5(random()::text), 1, 6);
        end if;

        insert into public.products (client_id, sku, name)
        values (p_client_id, v_sku, v_item_name)
        returning id into v_product_id;

        insert into public.square_item_mappings (client_id, square_catalog_object_id,
                                                square_item_name, product_id, mapped_by)
        values (p_client_id, v_cat_id, v_item_name, v_product_id, 'auto')
        on conflict (client_id, square_catalog_object_id) do nothing;

        v_unmapped := v_unmapped + 1;
      else
        v_product_id := v_mapping.product_id;
      end if;
    else
      -- no catalog object id; create a generic product
      v_sku := 'SQ-ITEM-' || substr(md5(random()::text), 1, 8);
      insert into public.products (client_id, sku, name)
      values (p_client_id, v_sku, v_item_name)
      returning id into v_product_id;
      v_unmapped := v_unmapped + 1;
    end if;

    insert into public.order_lines (order_id, client_id, product_id, qty_requested, notes)
    values (v_order_id, p_client_id, v_product_id, (v_line->>'qty')::numeric,
            coalesce(v_line->>'notes',''));
  end loop;

  return jsonb_build_object('status','created','order_id',v_order_id,'unmapped',v_unmapped);
end;
$$;

revoke all on function public.import_square_order(uuid,uuid,text,timestamptz,text,text,text,text,text,jsonb) from public, anon;
grant execute on function public.import_square_order(uuid,uuid,text,timestamptz,text,text,text,text,text,jsonb) to authenticated, service_role;
