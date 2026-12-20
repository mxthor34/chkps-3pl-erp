#!/usr/bin/env python3
"""CHKPS print agent (simplified).

Polls Supabase for orders ready to print (status 'packed'), renders a ZPL
label per order, prints to the configured Zebra printer, and marks the order
as printed. No scale/weight, no logos.

Run: python3 agent.py --config config.json
"""
import argparse, json, time, threading
from config import load
import printer
from supabase_client import SupabaseClient
from zpl import render_label

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--config', default='config.json')
    args = ap.parse_args()
    cfg = load(args.config)
    client = SupabaseClient(cfg['supabase_url'], cfg['supabase_anon_key'])
    token = client.login(cfg['station_user_email'], cfg['station_user_password'])
    printed_file = cfg.get('printed_file', '/data/printed.json')
    try:
        printed = set(json.load(open(printed_file)))
    except Exception:
        printed = set()
    print('logged in; polling every', cfg.get('poll_interval_s', 30), 's')
    while True:
        try:
            orders = client.get('orders?select=id,order_no,status,ship_to_name,ship_to_address,requested_ship_date&status=eq.packed')
            for o in orders or []:
                if o['id'] in printed:
                    continue
                lines = client.get(f"order_lines?select=qty_requested,products(sku)&order_id=eq.{o['id']}")
                lns = [(ln['products']['sku'], ln['qty_requested']) for ln in (lines or [])]
                zpl = render_label(o['order_no'], o.get('ship_to_name',''), o.get('ship_to_address',''),
                                   o.get('requested_ship_date') or '', lns)
                printer.print_zpl(cfg['printer_host'], cfg.get('printer_port', 9100), zpl)
                printed.add(o['id'])
                json.dump(list(printed), open(printed_file, 'w'))
                print('printed', o['order_no'])
        except Exception as e:
            print('error:', e)
        time.sleep(cfg.get('poll_interval_s', 30))

if __name__ == '__main__':
    main()
