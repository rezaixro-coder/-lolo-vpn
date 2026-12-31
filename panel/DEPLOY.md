# LOLO VPN panel: deploy notes

Cloudflare account 56434a51f701ea6f6cb40a495898d404 (rpalang268).
Worker `lolo-vpn-panel`, D1 database `lolo-vpn-panel` (id 6d35b25e-0b23-4a46-b7e9-d0c2edab0553).

URL: https://lolo-vpn-panel.rpalang268.workers.dev

The Cloudflare API token is kept outside the repo (never commit it).

Redeploy: `PUT /accounts/$ACCOUNT/workers/scripts/lolo-vpn-panel` as multipart
(metadata JSON + `worker.js`). Schema: `schema.sql`.

The admin password is set on first visit and stored hashed in the D1 `settings` table.
