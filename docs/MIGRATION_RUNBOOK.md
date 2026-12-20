# CHKPS Migration Runbook (host-to-host)

Validated on 2026-12-20: full dump → restore into a fresh self-hosted
Supabase instance succeeded (orders 4, ledger 6, clients 1, staff 1, client 1,
auth users 2). Non-fatal warnings (SET ROLE / default privileges / secrets)
are expected and do not affect app data.

## What moves

1. This git repo (code + migrations + seed + selfhost stack + docs).
2. The Supabase stack directory `supabase/selfhost/` (compose + `.env`).
3. A full database dump (custom format) of the `postgres` database.
4. The print agent's `/data` volume (printed.json, offline queue) if used.

## Source machine — export

```bash
# 1. Stop writes (optional): pause the print agent and ask staff to stop.
# 2. Dump the database (full, includes auth users).
cd /path/to/supabase/selfhost
podman exec supabase-db pg_dump -U postgres -d postgres -Fc \
  -f /tmp/chkps.dump
# 3. Copy dump out of the container.
podman cp supabase-db:/tmp/chkps.dump ./chkps.dump
# 4. Stop the stack.
podman-compose -f docker-compose.yml -f docker-compose.pg17.yml down
```

## Target machine — import

```bash
# 1. Install podman (or docker). Clone/copy the repo.
# 2. Start the stack (images will pull on first run).
cd chkps-3pl-erp/supabase/selfhost
podman-compose -f docker-compose.yml -f docker-compose.pg17.yml up -d
# Wait for supabase-db healthy.
# 3. Restore the dump.
podman cp chkps.dump supabase-db:/tmp/chkps.dump
podman exec supabase-db pg_restore -U postgres -d postgres \
  --no-owner --no-privileges /tmp/chkps.dump
# Expect non-fatal warnings (SET ROLE, default privileges, secrets). Verify:
podman exec -i supabase-db psql -U postgres -d postgres -c \
  "select count(*) from public.orders; select count(*) from public.clients; select count(*) from auth.users;"
# 4. Point frontends at the new host: edit web/*/config.js (gitignored)
#    SUPABASE_URL = http://<new-host>:8000
# 5. Serve web/ (nginx compose or any static server).
# 6. If the print agent is used, copy its /data volume and config.json.
```

## Post-migration checks

- Log in to Studio (http://<host>:8000) with DASHBOARD_USERNAME/PASSWORD from .env.
- RLS smoke test: log in as admin and client users; verify inventory/orders scope.
- Run the `health-check` skill; require two consecutive passes.
- Rotate the demo secrets in `.env` (POSTGRES_PASSWORD, JWT_SECRET, ANON_KEY,
  SERVICE_ROLE_KEY, DASHBOARD_PASSWORD) before production use. Regenerate JWT
  keys with the Supabase self-hosted docs; update config.js files.

## Notes

- No machine-specific absolute paths are used in application code; all config
  comes from env/config files.
- The stack directory + dump are the entire portable unit. Do not copy the
  podman image cache; images re-pull on the target.
- Auth users live in the `auth` schema and are included in the full dump, so
  staff/client logins survive the move. Do not exclude the auth schema.
