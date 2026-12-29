// CHKPS geocoding proxy (Photon). Server-side to avoid CORS restrictions.
import "@supabase/functions-js/edge-runtime.d.ts";

export default {
  fetch: async (req: Request) => {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Headers": "content-type",
      "Access-Control-Allow-Methods": "GET, OPTIONS",
    };
    if (req.method === "OPTIONS") return new Response(null, { headers: cors });

    const url = new URL(req.url);
    const q = url.searchParams.get("q");
    if (!q) return new Response(JSON.stringify({ error: "missing q param" }), { status: 400, headers: cors });

    try {
      const res = await fetch(`https://photon.chkps.co/api?q=${encodeURIComponent(q)}&limit=1`);
      const data = await res.json();
      return new Response(JSON.stringify(data), { status: 200, headers: { ...cors, "Content-Type": "application/json" } });
    } catch (e) {
      return new Response(JSON.stringify({ error: String(e) }), { status: 500, headers: cors });
    }
  },
};
