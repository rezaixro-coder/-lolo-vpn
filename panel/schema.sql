-- LOLO VPN panel (panel/worker.js). Every statement is safe to run again:
-- the Worker also runs these itself (ensureSchema) before it first uses D1.

-- Access codes: a data limit and an expiry each; the first device that uses
-- a code keeps it.
CREATE TABLE IF NOT EXISTS users (
  code TEXT PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  quota_bytes INTEGER NOT NULL DEFAULT 0,   -- 0 = unlimited
  used_bytes INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER NOT NULL DEFAULT 0,    -- unix ms, 0 = never
  enabled INTEGER NOT NULL DEFAULT 1,
  device TEXT NOT NULL DEFAULT '',          -- first device that used the code
  created_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL DEFAULT 0
);

-- Key/value settings: admin_hash, mode, limits, the linked account (sealed),
-- the cached access token and proxy pass (sealed), the shared quota.
CREATE TABLE IF NOT EXISTS settings (k TEXT PRIMARY KEY, v TEXT NOT NULL);

-- Every app install that asked for a pass (shared account).
CREATE TABLE IF NOT EXISTS devices (
  id TEXT PRIMARY KEY,                      -- the app's random install id
  name TEXT NOT NULL DEFAULT '',            -- set by the admin
  code TEXT NOT NULL DEFAULT '',            -- access code it used, if any
  platform TEXT NOT NULL DEFAULT '',
  version TEXT NOT NULL DEFAULT '',
  ip TEXT NOT NULL DEFAULT '',
  country TEXT NOT NULL DEFAULT '',
  first_seen INTEGER NOT NULL,
  last_seen INTEGER NOT NULL DEFAULT 0,
  last_pass INTEGER NOT NULL DEFAULT 0,
  passes INTEGER NOT NULL DEFAULT 0,
  blocked INTEGER NOT NULL DEFAULT 0,
  day TEXT NOT NULL DEFAULT '',             -- UTC day of day_bytes (YYYY-MM-DD)
  day_bytes INTEGER NOT NULL DEFAULT 0,
  month TEXT NOT NULL DEFAULT '',           -- UTC month of month_bytes (YYYY-MM)
  month_bytes INTEGER NOT NULL DEFAULT 0,
  total_bytes INTEGER NOT NULL DEFAULT 0,
  cap_daily_bytes INTEGER NOT NULL DEFAULT -1,   -- -1 = panel default, 0 = none
  cap_monthly_bytes INTEGER NOT NULL DEFAULT -1
);
CREATE INDEX IF NOT EXISTS devices_last_seen ON devices (last_seen);

-- Admin sign-ins: only the SHA-256 of each session token is kept.
CREATE TABLE IF NOT EXISTS sessions (
  token_hash TEXT PRIMARY KEY,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);

-- Fixed-window counters for the rate limits.
CREATE TABLE IF NOT EXISTS ratelimit (
  k TEXT PRIMARY KEY,
  win INTEGER NOT NULL,
  n INTEGER NOT NULL
);
