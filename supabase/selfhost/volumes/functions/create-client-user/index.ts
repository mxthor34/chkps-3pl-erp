// Creates a Supabase Auth user for a portal client and links it to a client.
// Called by staff dashboard. Requires a valid staff JWT in Authorization header.
import "@supabase/functions-js/edge-runtime.d.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

export default {
  fetch: async (req: Request) => {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "authorization, content-type, apikey",
      "Access-Control-Allow-Methods": "POST, OPTIONS",
    };
    if (req.method === "OPTIONS") return new Response(null, { headers: cors });

    const authHeader = req.headers.get("Authorization") || "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    if (!jwt) return new Response(JSON.stringify({ error: "missing auth" }), { status: 401, headers: { ...cors, "Content-Type": "application/json" } });

    // verify caller is staff
    const userRes = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
      headers: { "Authorization": "Bearer " + jwt, "apikey": SERVICE_ROLE_KEY },
    });
    if (!userRes.ok) return new Response(JSON.stringify({ error: "invalid session" }), { status: 401, headers: { ...cors, "Content-Type": "application/json" } });
    const caller = await userRes.json();

    const staffRes = await fetch(`${SUPABASE_URL}/rest/v1/staff_users?user_id=eq.${caller.id}&select=role,active`, {
      headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY },
    });
    const staffRows = await staffRes.json();
    if (!Array.isArray(staffRows) || !staffRows.length || !staffRows[0].active) {
      return new Response(JSON.stringify({ error: "staff account required" }), { status: 403, headers: { ...cors, "Content-Type": "application/json" } });
    }

    const body = await req.json();
    const { client_id, email, password } = body || {};
    if (!client_id || !email || !password) {
      return new Response(JSON.stringify({ error: "client_id, email, password required" }), { status: 400, headers: { ...cors, "Content-Type": "application/json" } });
    }

    // create auth user (admin API)
    const createRes = await fetch(`${SUPABASE_URL}/auth/v1/admin/users`, {
      method: "POST",
      headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY, "Content-Type": "application/json" },
      body: JSON.stringify({ email, password, email_confirm: true }),
    });
    if (!createRes.ok) {
      const txt = await createRes.text();
      return new Response(JSON.stringify({ error: "create user failed", detail: txt }), { status: 400, headers: { ...cors, "Content-Type": "application/json" } });
    }
    const newUser = await createRes.json();

    // link to client
    const linkRes = await fetch(`${SUPABASE_URL}/rest/v1/client_users`, {
      method: "POST",
      headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY, "Content-Type": "application/json", "Prefer": "return=representation" },
      body: JSON.stringify({ user_id: newUser.id, client_id, active: true }),
    });
    if (!linkRes.ok) {
      const txt = await linkRes.text();
      return new Response(JSON.stringify({ error: "link failed", detail: txt }), { status: 400, headers: { ...cors, "Content-Type": "application/json" } });
    }

    return new Response(JSON.stringify({ user_id: newUser.id, email: newUser.email }), {
      status: 200, headers: { ...cors, "Content-Type": "application/json" },
    });
  },
};
