-- CHKPS Phase 2: inventory on-hand views + cycle count / adjustment flow.

-- ---------------------------------------------------------------- on-hand view
create or replace view public.inventory_on_hand with (security_invoker = true) as
select
  sl.client_id,
  sl.product_id,
  sl.lot_id,
  sl.location_id,
  p.sku,
  p.name as product_name,
  c.name as client_name,
  l.lot_code,
  loc.code as location_code,
  coalesce(sum(sl.qty), 0)::numeric(12,2) as on_hand_qty,
  max(sl.created_at) as last_activity
from public.stock_ledger sl
join public.products p on p.id = sl.product_id
join public.clients c on c.id = sl.client_id
left join public.inventory_lots l on l.id = sl.lot_id
left join public.locations loc on loc.id = sl.location_id
group by sl.client_id, sl.product_id, sl.lot_id, sl.location_id,
         p.sku, p.name, c.name, l.lot_code, loc.code;

-- ---------------------------------------------------------------- cycle counts
create table if not exists public.cycle_counts (
  id            uuid primary key default gen_random_uuid(),
  client_id     uuid not null references public.clients(id),
  product_id    uuid not null references public.products(id),
  lot_id        uuid references public.inventory_lots(id),
  location_id   uuid references public.locations(id),
  expected_qty  numeric(12,2) not null,
  counted_qty   numeric(12,2) not null check (counted_qty >= 0),
  delta_qty     numeric(12,2) not null,
  counted_by    text not null default '',
  note          text not null default '',
  created_at    timestamptz not null default now()
);

alter table public.cycle_counts enable row level security;

create policy cycle_counts_staff on public.cycle_counts
  for all using (public.is_chkps_staff()) with check (public.is_chkps_staff());
create policy cycle_counts_client_read on public.cycle_counts
  for select using (client_id = public.current_client_id());

grant select, insert on public.cycle_counts to authenticated;

-- ---------------------------------------------------------------- helper
create or replace function public.current_on_hand(
  p_client_id uuid, p_product_id uuid,
  p_lot_id uuid, p_location_id uuid
) returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(qty), 0)::numeric(12,2)
  from public.stock_ledger
  where client_id = p_client_id
    and product_id = p_product_id
    and (p_lot_id is null or lot_id is not distinct from p_lot_id)
    and (p_location_id is null or location_id is not distinct from p_location_id);
$$;

-- ---------------------------------------------------------------- RPC
create or replace function public.record_cycle_count(
  p_client_id uuid,
  p_product_id uuid,
  p_lot_id uuid,
  p_location_id uuid,
  p_counted_qty numeric,
  p_note text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_expected numeric;
  v_delta numeric;
  v_cc uuid;
  v_actor text;
begin
  if not public.is_chkps_staff() then raise exception 'NOT_STAFF'; end if;

  v_expected := public.current_on_hand(p_client_id, p_product_id, p_lot_id, p_location_id);
  v_delta := round(p_counted_qty - v_expected, 2);
  v_actor := coalesce(auth.email(), 'staff');

  insert into public.cycle_counts (client_id, product_id, lot_id, location_id,
                                   expected_qty, counted_qty, delta_qty, counted_by, note)
  values (p_client_id, p_product_id, p_lot_id, p_location_id,
          v_expected, p_counted_qty, v_delta, v_actor, coalesce(p_note,''))
  returning id into v_cc;

  if v_delta <> 0 then
    insert into public.stock_ledger (client_id, product_id, lot_id, location_id,
                                     txn_type, qty, ref_type, ref_id, actor, note)
    values (p_client_id, p_product_id, p_lot_id, p_location_id, 'adjust',
            v_delta, 'cycle_count', v_cc, v_actor,
            coalesce(p_note,'') || ' (cycle count)');
  end if;

  insert into public.audit_log (entity, entity_id, action, actor, detail)
  values ('cycle_count', v_cc, 'recorded', v_actor,
          jsonb_build_object('client_id', p_client_id, 'product_id', p_product_id,
                             'expected', v_expected, 'counted', p_counted_qty,
                             'delta', v_delta));

  return jsonb_build_object('cycle_count_id', v_cc, 'expected', v_expected,
                            'counted', p_counted_qty, 'delta', v_delta,
                            'adjusted', v_delta <> 0);
end;
$$;

revoke all on function public.current_on_hand(uuid,uuid,uuid,uuid) from public, anon;
revoke all on function public.record_cycle_count(uuid,uuid,uuid,uuid,numeric,text) from public, anon;
grant execute on function public.current_on_hand(uuid,uuid,uuid,uuid) to anon, authenticated;
grant execute on function public.record_cycle_count(uuid,uuid,uuid,uuid,numeric,text) to authenticated;
grant execute on function public.current_on_hand(uuid,uuid,uuid,uuid) to service_role;
grant execute on function public.record_cycle_count(uuid,uuid,uuid,uuid,numeric,text) to service_role;