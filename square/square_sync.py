#!/usr/bin/env python3
"""CHKPS Square daily sync (Phase B).

Polls Square Orders API for each active connection and imports new orders
into CHKPS via the import_square_order RPC. Idempotent (dedupes by Square
order ID). Unmapped Square items are tagged for review in square_item_mappings.

Run:  python3 square_sync.py --config config.json
Cron: daily via systemd timer (see SETUP.md).
"""
import argparse, json, time, urllib.request, urllib.error
from datetime import datetime, timezone, timedelta

def load_config(path):
    with open(path) as f:
        return json.load(f)

def sb_rpc(cfg, fn, payload, use_service=True):
    key = cfg['service_role_key'] if use_service else cfg['supabase_anon_key']
    url = cfg['supabase_url'].rstrip('/') + '/rest/v1/rpc/' + fn
    data = json.dumps(payload).encode()
    req = urllib.request.Request(url, data=data, method='POST')
    req.add_header('apikey', key)
    req.add_header('Authorization', 'Bearer ' + key)
    req.add_header('Content-Type', 'application/json')
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = resp.read()
        if not body:
            return None
        return json.loads(body)

def square_request(access_token, method, path, body=None):
    url = 'https://connect.squareup.com' + path
    data = json.dumps(body).encode() if body else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header('Authorization', 'Bearer ' + access_token)
    req.add_header('Square-Version', '2024-01-18')
    req.add_header('Content-Type', 'application/json')
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = resp.read()
        if not body:
            return None
        return json.loads(body)

def search_orders(access_token, location_id, start_at):
    orders = []
    cursor = None
    while True:
        body = {
            'location_ids': [location_id],
            'query': {
                'filter': {
                    'created_at': {'start_at': start_at}
                },
                'sort': {'sort_field': 'CREATED_AT', 'sort_order': 'DESC'}
            },
            'limit': 100
        }
        if cursor:
            body['cursor'] = cursor
        resp = square_request(access_token, 'POST', '/v2/orders/search', body)
        page_orders = resp.get('orders', [])
        orders.extend(page_orders)
        cursor = resp.get('cursor')
        # Stop paginating if we've gone past the start_at date
        if page_orders:
            last_created = page_orders[-1].get('created_at', '')
            if last_created and last_created < start_at:
                break
        if not cursor:
            break
        time.sleep(0.2)  # be polite
    return orders

def extract_fulfillment_address(sq_order):
    """Extract ship-to name, address, and phone from Square order fulfillments."""
    name = ''
    address = ''
    phone = ''
    for f in sq_order.get('fulfillments', []) or []:
        details = f.get('shipment_details') or f.get('delivery_details') or {}
        recipient = details.get('recipient', {}) or {}
        if not name:
            name = recipient.get('display_name', '') or ''
        addr = recipient.get('address', {}) or {}
        if addr and not address:
            parts = []
            if addr.get('address_line_1'):
                parts.append(addr['address_line_1'])
            if addr.get('address_line_2'):
                parts.append(addr['address_line_2'])
            if addr.get('locality'):
                parts.append(addr['locality'])
            if addr.get('administrative_district_level_1'):
                parts.append(addr['administrative_district_level_1'])
            if addr.get('postal_code'):
                parts.append(addr['postal_code'])
            address = ', '.join(parts)
        if not phone:
            phone = recipient.get('phone_number', '') or ''
    # fallback to order-level customer details
    if not name:
        cust = sq_order.get('customer_details') or {}
        name = cust.get('buyer_email', '') or ''
    if not phone:
        cust = sq_order.get('customer_details') or {}
        phone = cust.get('buyer_phone_number', '') or ''
    return name, address, phone

def map_order(sq_order, client_id, conn_id):
    lines = []
    for li in sq_order.get('line_items', []):
        qty = li.get('quantity', '1')
        try:
            qty = float(qty)
        except ValueError:
            qty = 1.0
        lines.append({
            'square_catalog_object_id': li.get('catalog_object_id', ''),
            'square_item_name': li.get('name', ''),
            'square_variation_name': li.get('variation_name', ''),
            'qty': qty,
            'unit_price': (li.get('base_price_money') or {}).get('amount')
        })
    ship_to_name, ship_to_address, contact_phone = extract_fulfillment_address(sq_order)
    cust_name = ship_to_name or (sq_order.get('customer_details') or {}).get('buyer_email') or ''
    # Determine fulfillment type from Square fulfillments
    ftypes = [f.get('type') for f in (sq_order.get('fulfillments') or [])]
    if 'SHIPMENT' in ftypes:
        fulfillment_type = 'shipping'
    else:
        fulfillment_type = 'delivery'
    return {
        'p_connection_id': conn_id,
        'p_client_id': client_id,
        'p_square_order_id': sq_order['id'],
        'p_created_at': sq_order.get('created_at'),
        'p_state': sq_order.get('state', ''),
        'p_customer_name': cust_name,
        'p_ship_to_address': ship_to_address,
        'p_contact_phone': contact_phone,
        'p_fulfillment_type': fulfillment_type,
        'p_lines': lines
    }

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--config', default='config.json')
    ap.add_argument('--since', help='ISO timestamp override for all connections')
    args = ap.parse_args()
    cfg = load_config(args.config)

    conns = sb_rpc(cfg, 'list_square_connections', {})
    print(f'Found {len(conns)} active connection(s).')

    for conn in conns:
        conn_id = conn['id']
        client_id = conn['client_id']
        print(f"\n== Syncing {conn['client_name']} ({conn['merchant_id']}) ==")
        try:
            detail = sb_rpc(cfg, 'get_square_connection', {'p_connection_id': conn_id})
            token = detail['access_token']
            last_sync = args.since or detail.get('last_sync_at') or (datetime.now(timezone.utc) - timedelta(days=7)).isoformat()
            print(f'  last_sync: {last_sync}')

            orders = search_orders(token, detail['location_id'], last_sync)
            print(f'  found {len(orders)} Square order(s).')

            created = updated = unmapped = errors = 0
            for sq in orders:
                # Only sync recent orders (within the sync window by Square created_at).
                sq_created = sq.get('created_at', '')
                if sq_created and sq_created < last_sync:
                    continue
                # Only sync delivery or shipping orders. Skip pick-up and
                # unfulfilled/empty/invoice orders (not delivery or shipping).
                fulfillments = sq.get('fulfillments', []) or []
                ftypes = [f.get('type') for f in fulfillments]
                if not any(t in ('DELIVERY', 'SHIPMENT') for t in ftypes):
                    continue
                if sq.get('state') == 'CANCELED':
                    continue
                try:
                    payload = map_order(sq, client_id, conn_id)
                    res = sb_rpc(cfg, 'import_square_order', payload)
                    if res.get('status') == 'created':
                        created += 1
                        unmapped += res.get('unmapped', 0)
                    else:
                        updated += 1
                except Exception as e:
                    errors += 1
                    if errors <= 5:
                        print(f'    error importing {sq.get("id")}: {e}')
                        if hasattr(e, 'read'):
                            try:
                                print(f'      body: {e.read().decode()[:500]}')
                            except Exception:
                                pass

            new_last = datetime.now(timezone.utc).isoformat()
            sb_rpc(cfg, 'update_square_last_sync', {'p_connection_id': conn_id, 'p_last_sync_at': new_last})
            print(f'  created={created} updated={updated} unmapped_items={unmapped} errors={errors}')
        except Exception as e:
            print(f'  FAILED: {e}')

if __name__ == '__main__':
    main()