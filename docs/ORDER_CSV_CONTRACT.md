# CHKPS Order CSV Contract (v1)

Staff uploads a client-emailed CSV in the Orders tab. CHKPS parses, validates,
previews, then commits via `import_orders_csv` RPC. Dedupe key: `(client_code, order_no)`.

## Columns (header row required; order flexible by header name)

| Column | Required | Type | Notes |
|---|---|---|---|
| `client_code` | yes | text | Must match an existing client's `code`. |
| `order_no` | yes | text | Client's order number; dedupe key with client_code. |
| `requested_ship_date` | no | ISO date (YYYY-MM-DD) | Defaults to null. |
| `customer_name` | no | text | End customer (ship-to) name. |
| `ship_to_address` | no | text | Delivery address for the route. |
| `contact_phone` | no | text | Phone number for the person who placed the order (alias: `phone`). Passed to the driver. |
| `sku` | yes | text | Must match an existing product SKU for that client. |
| `qty` | yes | positive number | Quantity requested. |
| `notes` | no | text | Free text. |

## Rules

- One CSV row = one order line. Multiple rows with the same `(client_code, order_no)`
  are grouped into one order with multiple lines.
- A duplicate `(client_code, order_no)` already in CHKPS is skipped (reported as
  `duplicate_order`), not overwritten.
- Unknown `client_code` or `sku` → row reported as `unknown_client` / `unknown_sku`,
  skipped; other rows still import.
- Invalid `qty` (<=0 or non-numeric) → `invalid_qty`.
- Invalid date → `invalid_date`.
- Import is all-or-nothing per order: if any line of an order is invalid, that
  whole order is skipped and reported; other orders still import.

## Source

`source = 'csv'` is set on imported orders. `source = 'manual'` for staff-entered,
`source = 'portal'` for client portal submissions.

## Client portal CSV variant

When a 3PL client uploads CSV in the portal, `client_code` is omitted (derived
from the logged-in user). Required columns: `order_no`, `sku`, `qty`.
Optional: `requested_ship_date`, `customer_name`, `ship_to_address`, `contact_phone` (alias `phone`), `notes`.
Same grouping/dedupe/validation rules apply; source is set to `portal`.
