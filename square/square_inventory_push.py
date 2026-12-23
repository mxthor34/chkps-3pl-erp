#!/usr/bin/env python3
"""CHKPS → Square inventory push (Option A).

Pushes CHKPS on-hand quantities to a client's dedicated Square location
(the "CHKPS warehouse" location) so the client's Square store reflects
CHKPS-held inventory.

Run:  python3 square_inventory_push.py --config config.json
Cron: every 15 min via systemd timer.
"""
import argparse, json, time, urllib.request, urllib.error, uuid
from datetime import datetime, timezone

def load_config(path):
    with open(path) as f:
        return json.load(f)

def sb_rpc(cfg, fn, payload):
    key = cfg['service_role_key']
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

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--config', default='config.json')
    args = ap.parse_args()
    cfg = load_config(args.config)

    conns = sb_rpc(cfg, 'list_square_connections', {}) or []
    pushed_total = 0
    for conn in conns:
        conn_id = conn['id']
        client_id = conn['client_id']
        inv_loc = conn.get('inventory_location_id', '')
        if not inv_loc:
            print(f"  {conn['client_name']}: no inventory location set, skipping")
            continue
        print(f"\n== Pushing inventory for {conn['client_name']} (location {inv_loc}) ==")
        try:
            detail = sb_rpc(cfg, 'get_square_connection', {'p_connection_id': conn_id})
            token = detail['access_token']

            # Get CHKPS on-hand inventory
            inv_url = cfg['supabase_url'].rstrip('/') + f'/rest/v1/inventory_on_hand?client_id=eq.{client_id}&select=sku,on_hand_qty'
            req = urllib.request.Request(inv_url)
            req.add_header('apikey', cfg['service_role_key'])
            req.add_header('Authorization', 'Bearer ' + cfg['service_role_key'])
            with urllib.request.urlopen(req, timeout=60) as resp:
                inv_rows = json.loads(resp.read())

            # Get item mappings for this client
            map_url = cfg['supabase_url'].rstrip('/') + f'/rest/v1/square_item_mappings?client_id=eq.{client_id}&select=square_catalog_object_id,product_id,status'
            req2 = urllib.request.Request(map_url)
            req2.add_header('apikey', cfg['service_role_key'])
            req2.add_header('Authorization', 'Bearer ' + cfg['service_role_key'])
            with urllib.request.urlopen(req2, timeout=60) as resp:
                mappings = {m['square_catalog_object_id']: m for m in json.loads(resp.read())}

            # Build changes
            changes = []
            for row in inv_rows:
                sku = row['sku']
                # find the square catalog object id for this product
                # We need product_id -> square_catalog_object_id mapping
                pass

            # Actually, we need to map CHKPS product to Square catalog object.
            # The mapping is square_item_mappings: product_id -> square_catalog_object_id
            # But inventory_on_hand gives sku, not product_id. Let me get product_id.
            prod_url = cfg['supabase_url'].rstrip('/') + f'/rest/v1/products?client_id=eq.{client_id}&select=id,sku'
            req3 = urllib.request.Request(prod_url)
            req3.add_header('apikey', cfg['service_role_key'])
            req3.add_header('Authorization', 'Bearer ' + cfg['service_role_key'])
            with urllib.request.urlopen(req3, timeout=60) as resp:
                products = {p['sku']: p['id'] for p in json.loads(resp.read())}

            # Reverse mapping: product_id -> square_catalog_object_id
            prod_to_square = {}
            for m in mappings.values():
                if m.get('product_id') and m.get('square_catalog_object_id'):
                    prod_to_square[m['product_id']] = m['square_catalog_object_id']

            now = datetime.now(timezone.utc).isoformat()
            changes = []
            for row in inv_rows:
                sku = row['sku']
                on_hand = int(row['on_hand_qty'])
                product_id = products.get(sku)
                if not product_id:
                    continue
                square_cat_id = prod_to_square.get(product_id)
                if not square_cat_id:
                    continue
                changes.append({
                    'type': 'PHYSICAL_COUNT',
                    'physical_count': {
                        'reference_id': f'chkps-{client_id}-{sku}',
                        'catalog_object_id': square_cat_id,
                        'location_id': inv_loc,
                        'quantity': str(on_hand),
                        'occurred_at': now
                    }
                })

            if not changes:
                print('  no mappable items to push')
                continue

            # Push in batches of 100
            for i in range(0, len(changes), 100):
                batch = changes[i:i+100]
                body = {
                    'idempotency_key': str(uuid.uuid4()),
                    'changes': batch
                }
                try:
                    resp = square_request(token, 'POST', '/v2/inventory/changes/batch-create', body)
                    print(f'  pushed {len(batch)} item(s)')
                except Exception as e:
                    print(f'  push error: {e}')
            pushed_total += len(changes)
        except Exception as e:
            print(f'  FAILED: {e}')

    print(f'\nTotal items pushed: {pushed_total}')

if __name__ == '__main__':
    main()
PY
echo "written"