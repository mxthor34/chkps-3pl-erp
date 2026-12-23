// CHKPS client-facing inventory API (Option C).
// Read-only endpoint: returns on-hand inventory for the authenticated client.
// Auth: X-API-Key header (hashed and verified server-side).
import "@supabase/functions-js/edge-runtime.d.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "x-api-key, content-type",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Content-Type": "application/json",
};

export default {
  fetch: async (req: Request) => {
    if (req.method === "OPTIONS") return new Response(null, { headers: CORS });

    const apiKey = req.headers.get("X-API-Key") || req.headers.get("x-api-key") || "";
    if (!apiKey) {
      return new Response(JSON.stringify({ error: "missing X-API-Key header" }), { status: 401, headers: CORS });
    }

    // verify key → client_id
    const verifyRes = await fetch(`${SUPABASE_URL}/rest/v1/rpc/verify_client_api_key`, {
      method: "POST",
      headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY, "Content-Type": "application/json" },
      body: JSON.stringify({ p_raw_key: apiKey }),
    });
    if (!verifyRes.ok) {
      return new Response(JSON.stringify({ error: "key verification failed" }), { status: 401, headers: CORS });
    }
    const clientId = await verifyRes.json();
    if (!clientId) {
      return new Response(JSON.stringify({ error: "invalid or revoked API key" }), { status: 401, headers: CORS });
    }

    const url = new URL(req.url);
    const skuFilter = url.searchParams.get("sku");

    // fetch inventory on hand for this client
    let query = `${SUPABASE_URL}/rest/v1/inventory_on_hand?client_id=eq.${clientId}&select=sku,product_name,on_hand_qty,lot_code,location_code,last_activity`;
    if (skuFilter) {
      query += `&sku=eq.${encodeURIComponent(skuFilter)}`;
    }
    const invRes = await fetch(query, {
      headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY },
    });
    if (!invRes.ok) {
      return new Response(JSON.stringify({ error: "inventory fetch failed" }), { status: 500, headers: CORS });
    }
    const rows = await invRes.json();

    // aggregate by SKU (sum across lots/locations)
    const bySku: Record<string, { sku: string; product_name: string; on_hand: number; lots: string[]; last_activity: string | null }> = {};
    for (const r of rows || []) {
      if (!bySku[r.sku]) {
        bySku[r.sku] = { sku: r.sku, product_name: r.product_name, on_hand: 0, lots: [], last_activity: null };
      }
      bySku[r.sku].on_hand += Number(r.on_hand_qty || 0);
      if (r.lot_code) bySku[r.sku].lots.push(r.lot_code);
      if (r.last_activity && (!bySku[r.sku].last_activity || r.last_activity > bySku[r.sku].last_activity)) {
        bySku[r.sku].last_activity = r.last_activity;
      }
    }
    const inventory = Object.values(bySku);

    return new Response(JSON.stringify({
      client_id: clientId,
      inventory,
      updated_at: new Date().toISOString(),
    }), { status: 200, headers: CORS });
  },
};
