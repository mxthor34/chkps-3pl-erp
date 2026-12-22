-- CHKPS: allow unmapped Square items in order_lines (product_id nullable).

alter table public.order_lines alter column product_id drop not null;
alter table public.order_lines add column if not exists square_catalog_object_id text not null default '';

-- Backfill product_id when a mapping is created/updated.
create or replace function public.backfill_square_mapping()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.product_id is not null then
    update public.order_lines
       set product_id = new.product_id
     where client_id = new.client_id
       and square_catalog_object_id = new.square_catalog_object_id
       and product_id is null;
  end if;
  return new;
end;
$$;

drop trigger if exists square_mapping_backfill on public.square_item_mappings;
create trigger square_mapping_backfill
  after insert or update of product_id on public.square_item_mappings
  for each row execute function public.backfill_square_mapping();