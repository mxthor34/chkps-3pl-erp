// CHKPS geocoding proxy (Photon). Server-side to avoid CORS restrictions.
import "@supabase/functions-js/edge-runtime.d.ts";

// Virginia bounding box (approximate)
const VA_LAT_MIN = 36.5, VA_LAT_MAX = 39.5;
const VA_LON_MIN = -84.0, VA_LON_MAX = -75.0;

function inVirginia(coords: number[]): boolean {
  const [lon, lat] = coords;
  return lat >= VA_LAT_MIN && lat <= VA_LAT_MAX && lon >= VA_LON_MIN && lon <= VA_LON_MAX;
}

function hasState(q: string): boolean {
  const upper = q.toUpperCase();
  if (upper.includes("VIRGINIA")) return true;
  const states = ["AL","AK","AZ","AR","CA","CO","CT","DE","FL","GA","HI","ID","IL","IN","IA","KS","KY","LA","ME","MD","MA","MI","MN","MS","MO","MT","NE","NV","NH","NJ","NM","NY","NC","ND","OH","OK","OR","PA","RI","SC","SD","TN","TX","UT","VT","VA","WA","WV","WI","WY","DC"];
  for (const st of states) {
    const re = new RegExp("\\b" + st + "\\b");
    if (re.test(upper)) return true;
  }
  return false;
}

async function tryQuery(q: string): Promise<any> {
  try {
    const res = await fetch(`https://photon.chkps.co/api?q=${encodeURIComponent(q)}&limit=3`);
    const data = await res.json();
    if (data.features && data.features.length > 0) {
      // Prefer results in Virginia
      for (const f of data.features) {
        if (inVirginia(f.geometry.coordinates)) {
          return { type: "FeatureCollection", features: [f] };
        }
      }
      // If no Virginia result, return first result
      return { type: "FeatureCollection", features: [data.features[0]] };
    }
    return null;
  } catch (e) {
    return null;
  }
}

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

    const base = q.trim();

    // Try multiple query variants, preferring Virginia results
    const variants = [];
    if (!hasState(base)) {
      variants.push(base + ", Virginia");
      variants.push(base + ", Virginia, USA");
    }
    variants.push(base);
    // Also try with ", Richmond, VA" appended if no city present
    if (!base.toLowerCase().includes("richmond") && !base.toLowerCase().includes("va")) {
      variants.push(base + ", Richmond, VA");
    }

    for (const v of variants) {
      const result = await tryQuery(v);
      if (result) {
        return new Response(JSON.stringify(result), { status: 200, headers: { ...cors, "Content-Type": "application/json" } });
      }
    }

    // No results at all
    return new Response(JSON.stringify({ type: "FeatureCollection", features: [] }), { status: 200, headers: { ...cors, "Content-Type": "application/json" } });
  },
};
