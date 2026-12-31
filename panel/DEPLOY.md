# LOLO VPN panel: deploy notes

Cloudflare account 5dbbae33b88969f1a4568998be84dae9 (workers.dev subdomain
`rexalolo44`). Worker `lolo-vpn-panel`, D1 database `lolo-vpn-panel`
(id aca51ec7-9d17-4123-9bf9-bdc62cfa7305), cron `*/10 * * * *`, secret
`LINK_KEY` (kept only in Cloudflare).

URL: https://lolo-vpn-panel.rexalolo44.workers.dev (the apps' built-in panel,
`DefaultSharedServer` in core/internal/service/shared.go; a copy can use another
with `network.shared_panel` in config.json).

The Cloudflare API token is kept outside the repo (never commit it). It needs
Workers Scripts: Edit and D1: Edit on the account.

## What the panel does

The owner links one Firefox Account (its OAuth refresh token, sealed with
AES-GCM in D1). Every LOLO VPN install without an account of its own asks
`POST /api/client/pass` for a short-lived Mozilla proxy pass, which the Worker
mints from that account (FxA client 5882386c6d801776 → Guardian
`/api/v1/fpn/token`) and shares while it is valid, and reports its traffic to
`POST /api/client/usage` every minute. The admin page at `/` (FA/EN) sets
open or access-code mode, device caps, rate limits, and blocks devices.

## Deploy (API, no wrangler)

```sh
export CF_API_TOKEN=...            # never commit
ACC=5dbbae33b88969f1a4568998be84dae9
DB=aca51ec7-9d17-4123-9bf9-bdc62cfa7305
API=https://api.cloudflare.com/client/v4/accounts/$ACC

# 1. Schema (the Worker also creates missing tables on first use).
jq -Rs '{sql: .}' schema.sql | curl -sS -X POST "$API/d1/database/$DB/query" \
  -H "Authorization: Bearer $CF_API_TOKEN" -H 'Content-Type: application/json' --data @-

# 2. The Worker (ES module, D1 binding DB).
cat > /tmp/metadata.json <<EOF
{"main_module":"worker.js","compatibility_date":"2025-01-01",
 "bindings":[{"type":"d1","name":"DB","id":"$DB"}]}
EOF
curl -sS -X PUT "$API/workers/scripts/lolo-vpn-panel" \
  -H "Authorization: Bearer $CF_API_TOKEN" \
  -F "metadata=@/tmp/metadata.json;type=application/json" \
  -F "worker.js=@worker.js;type=application/javascript+module"

# 3. LINK_KEY seals the linked account (keep a copy: changing it means linking again).
curl -sS -X PUT "$API/workers/scripts/lolo-vpn-panel/secrets" \
  -H "Authorization: Bearer $CF_API_TOKEN" -H 'Content-Type: application/json' \
  --data "{\"name\":\"LINK_KEY\",\"text\":\"$(openssl rand -base64 32)\",\"type\":\"secret_text\"}"

# 4. Cron every 10 minutes (mints the next pass ahead, cleans up).
curl -sS -X PUT "$API/workers/scripts/lolo-vpn-panel/schedules" \
  -H "Authorization: Bearer $CF_API_TOKEN" -H 'Content-Type: application/json' \
  --data '[{"cron":"*/10 * * * *"}]'

# 5. workers.dev route on (once).
curl -sS -X POST "$API/workers/scripts/lolo-vpn-panel/subdomain" \
  -H "Authorization: Bearer $CF_API_TOKEN" -H 'Content-Type: application/json' --data '{"enabled":true}'
```

Check: `GET /api/health` must answer `"version":2` with `features`
`["shared-account","access-codes"]`; `GET /api/client/info` answers
`{"ok":true,"mode":...,"linked":...}`. The 1.0.32 Worker answers health
without a version and 404 for `/api/client/info`.

## First use (owner)

1. Open the panel URL, set the admin password (8+ characters; stored hashed
   in D1; or set the Worker secret `ADMIN_PASSWORD` instead).
2. Link the Firefox Account, either way:
   - in the LOLO VPN app (with that account signed in on this device):
     Accounts → LOLO shared account → "Share my account through the panel",
     enter the admin password (the app posts the account's refresh token to
     `/api/admin/link`); or
   - in the panel: paste the refresh token.
3. Panel → Test mint (and Probe): a pass must come back with the quota.
4. Choose open (anyone) or access codes, and the device caps.

Every new install then connects with "Connect with LOLO, no account needed"
(the default on the first run; Accounts → Automatic / LOLO shared / My own
accounts changes it).

Before the owner links (or while the panel cannot be reached from a
device that it never served), Automatic falls back to the normal Firefox
Account sign-in: the app shows "add an account" as before, and the
Accounts card says why. The app asks `/api/client/info` again every 10
minutes (2 when unreachable, and whenever a mode is tapped) and goes back
to the shared account once one is linked.

## Status log

- 2027-01-01: deployed the v2 Worker on the new account 5dbbae33…
  (rexalolo44): D1 created and schema applied, LINK_KEY set, cron on,
  workers.dev route on. `/api/health` answers version 2, `/api/client/info`
  `{"mode":"open","linked":false}`, `/api/client/pass` `not_linked`, and
  `/api/admin/setup` `{"needed":true}` (the owner sets the password).
  `DefaultSharedServer` points here from 1.0.33. The old account
  (56434a51…) is deactivated; the entry below is kept as history.

- 2027-01-01: the API token verifies (`/user/tokens/verify` active) but every
  account call answers 9109 "User was deactivated": the Cloudflare user
  behind the account is deactivated, so the v2 Worker was NOT deployed. The
  live Worker is still 1.0.32's (health without a version, no
  `/api/client/info`). Deploy with the steps above once the account works
  again, or with a token of another Cloudflare account (then change
  `DefaultSharedServer` or set `network.shared_panel`).
