// Square OAuth callback for CHKPS.
// Redirected to by Square after the merchant authorizes the app.
// Query params: ?code=...&state=<user_id>:<nonce>
// Exchanges the code for tokens, fetches the merchant/location, stores the
// connection in CHKPS (service role), then redirects back to the portal.

import "@supabase/functions-js/edge-runtime.d.ts";

const SQUARE_CLIENT_ID = Deno.env.get("SQUARE_CLIENT_ID") ?? "";
const SQUARE_CLIENT_SECRET = Deno.env.get("SQUARE_CLIENT_SECRET") ?? "";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const PORTAL_URL = Deno.env.get("PORTAL_URL") ?? "http://localhost:8099/portal/";
const REDIRECT_URI = Deno.env.get("SQUARE_REDIRECT_URI") ?? "http://localhost:8000/functions/v1/square-oauth-callback";

async function squareTokenExchange(code: string) {
  const res = await fetch("https://connect.squareup.com/oauth2/token", {
    method: "POST",
    headers: { "Content-Type": "application/json", "Square-Version": "2024-01-18" },
    body: JSON.stringify({
      client_id: SQUARE_CLIENT_ID,
      client_secret: SQUARE_CLIENT_SECRET,
      code,
      grant_type: "authorization_code",
      redirect_uri: REDIRECT_URI,
    }),
  });
  if (!res.ok) throw new Error("token exchange failed: " + (await res.text()));
  return await res.json();
}

async function squareLocations(accessToken: string) {
  const res = await fetch("https://connect.squareup.com/v2/locations", {
    headers: { "Authorization": "Bearer " + accessToken, "Square-Version": "2024-01-18" },
  });
  if (!res.ok) throw new Error("locations fetch failed: " + (await res.text()));
  const j = await res.json();
  // return ALL active locations (not just the first)
  return (j.locations || []).filter((l: { status?: string }) => l.status === "ACTIVE");
}

async function rpc(name: string, body: Record<string, unknown>) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      "apikey": SERVICE_ROLE_KEY,
      "Authorization": "Bearer " + SERVICE_ROLE_KEY,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`rpc ${name} failed: ${await res.text()}`);
  return await res.json();
}

export default {
  fetch: async (req: Request) => {
    const url = new URL(req.url);
    const code = url.searchParams.get("code");
    const state = url.searchParams.get("state") || "";
    const [userId] = state.split(":");
    console.log("OAuth callback: code=" + (code ? "present" : "MISSING") + " state=" + state + " userId=" + userId);

    if (!code || !userId) {
      return Response.redirect(PORTAL_URL + "?square=error&reason=missing_params", 302);
    }

    try {
      const tok = await squareTokenExchange(code);
      const accessToken = tok.access_token;
      const refreshToken = tok.refresh_token ?? "";
      const expiresAt = tok.expires_at ? new Date(tok.expires_at).toISOString() : null;
      const scopes = tok.scopes ? tok.scopes.join(" ") : "";

      // resolve CHKPS client from the user
      const userRes = await fetch(`${SUPABASE_URL}/rest/v1/client_users?user_id=eq.${userId}&select=client_id`, {
        headers: { "apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY },
      });
      const users = await userRes.json();
      console.log("client_users lookup for userId=" + userId + " returned: " + JSON.stringify(users));
      if (!users || !users.length) throw new Error("no client linked to user (userId=" + userId + ")");
      const clientId = users[0].client_id;

      const locs = await squareLocations(accessToken);
      if (!locs.length) throw new Error("no active Square locations found");

      for (const loc of locs) {
        await rpc("upsert_square_connection", {
          p_client_id: clientId,
          p_merchant_id: tok.merchant_id ?? "",
          p_location_id: loc.id,
          p_access_token: accessToken,
          p_refresh_token: refreshToken,
          p_expires_at: expiresAt,
          p_scopes: scopes,
        });
      }

      return Response.redirect(PORTAL_URL + "?square=connected&locations=" + locs.length, 302);
    } catch (e) {
      console.error(e);
      return Response.redirect(PORTAL_URL + "?square=error&reason=" + encodeURIComponent(String(e)), 302);
    }
  },
};
