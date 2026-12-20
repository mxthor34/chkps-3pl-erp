# CHKPS - 3PL ERP — Setup

Self-hosted Supabase backend. Run on this machine for dev; migrate the whole
stack directory to the production machine later.

## 1. Start the Supabase stack (self-hosted)

The stack lives in `/tmp/opencode/sb-docker/supabase/docker` (cloned from
supabase/supabase). For a permanent location, copy it into this repo under
`supabase/selfhost/` or keep it separate; the compose file + `.env` + volumes
are the portable unit.

```bash
cd /path/to/supabase/docker
cp .env.example .env   # already done for dev; use demo keys only for dev
podman-compose -f docker-compose.yml -f docker-compose.pg17.yml up -d
```

- Studio: http://localhost:8000
- API (Kong): http://localhost:8000
- DB: localhost:5432 (postgres / POSTGRES_PASSWORD from .env)

## 2. Apply migrations

```bash
cd /home/ham-been/chkps-3pl-erp
# via psql against the self-hosted DB
PGPASSWORD=<POSTGRES_PASSWORD> psql -h 127.0.0.1 -p 5432 -U postgres -d postgres \
  -f supabase/migrations/20270101000000_create_chkps_core.sql
PGPASSWORD=<POSTGRES_PASSWORD> psql -h 127.0.0.1 -p 5432 -U postgres -d postgres \
  -f supabase/seed/seed.sql
```

## 3. Wire the frontends

```bash
cp web/receive/config.example.js web/receive/config.js
# edit config.js: SUPABASE_URL=http://localhost:8000, SUPABASE_ANON_KEY=<ANON_KEY from .env>
# repeat for staff/ and portal/
```

Serve with `docker compose` (nginx) or any static server:
```bash
cd docker && docker-compose up -d   # or: python3 -m http.server 8080 in web/
```

## 4. Create staff + client users

In Studio → Authentication → Users, create a manager account, then insert into
`staff_users`:
```sql
insert into public.staff_users (user_id, role) values ('<auth-uid>', 'admin');
```
Client portal users: create auth user, then:
```sql
insert into public.client_users (user_id, client_id) values ('<auth-uid>', '<client-uuid>');
```

## 5. Migrate to another machine

1. Stop stack: `podman-compose down`.
2. Copy the whole `supabase/docker` directory (compose + .env + volumes) plus
   this repo to the new machine.
3. Start stack there; run migrations if schema not yet applied; point frontends'
   config.js at the new host.
4. Restore data via `pg_dump`/`pg_restore` if needed.

## Route optimization (free/open source)

The Delivery tab's **Optimize & build route** button uses:
- **Photon** (komoot, `photon.komoot.io`) for free geocoding of ship-to addresses
  (CORS-enabled, no signup).
- **OSRM Trip API** (public demo server `router.project-osrm.org`) for TSP
  optimization. Free, no signup, but rate-limited and not for production.

For production, self-host both (Docker, host-independent):
- OSRM: https://github.com/Project-OSRM/osrm-backend (download OSM extract for
  your region, run `osrm-extract`/`osrm-contract`/`osrm-routed`).
- Photon: https://github.com/komoot/photon (or Nominatim: https://github.com/osm-search/Nominatim).
- Point the frontend at your own hosts by changing the URLs in
  `web/staff/index.html`.

Store optimized coordinates on `orders.ship_to_lat`/`ship_to_lon` (cached) to
avoid re-geocoding.

No machine-specific absolute paths are used in application code.
