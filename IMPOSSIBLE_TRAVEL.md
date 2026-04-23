# Impossible Travel Detection

## What Was Implemented

### Detection logic (`session/session.go`)
- Haversine great-circle distance between two lat/lon pairs
- `CheckImpossibleTravel()` with dual condition: flags only when **both** speed > max threshold **and** distance > min threshold (reduces GeoIP false positives, modeled after Datadog)
- Simultaneous login handling (zero elapsed time) uses a 50km distance-only threshold
- Nil-safe: missing coordinates on either device returns no detection

### Data model changes
- `Device` struct: added `Latitude *float64`, `Longitude *float64` — captured from Cloudflare `Cf-Iplatitude` / `Cf-Iplongitude` headers via `httpx.ClientGeoLocation(r)`
- `Session` struct: added `ImpossibleTravelDetected bool` — set before `UpsertSession`, queryable by admin API / webhooks

### Database migrations
- `session_devices`: nullable `latitude`/`longitude` columns + composite index `(identity_id, nid, created_at DESC)`
- `sessions`: `impossible_travel_detected BOOLEAN NOT NULL DEFAULT FALSE`
- PostgreSQL, MySQL, CockroachDB (up + down)

### Persistence (`persistence/sql/devices/persister_devices.go`)
- `GetLatestDeviceByIdentity()` — most recent device for an identity, NID-scoped

### Configuration
- Schema validation in `embedx/config.schema.json`
- `session.impossible_travel.enabled` (default `false`)
- `session.impossible_travel.max_speed_kmh` (default `900`)
- `session.impossible_travel.min_distance_km` (default `500`)

### Integration (`session/manager_http.go`)
- `checkImpossibleTravel()` called from `ActivateSession()`, after device capture, before session persist
- Config-gated, non-blocking (errors swallowed, login never blocked)
- On detection: sets session flag, emits OTel `SessionImpossibleTravel` event, logs structured warning

### Tests
- 5 unit tests: positive detection, negative (enough time), dual condition (high speed + short distance), simultaneous login, nil safety
- 2 integration tests: coordinate capture from Cloudflare headers

---

## How to Test

### Unit tests

```bash
go test ./session/... -run "TestSession$" -v
```

### Manual curl tests

Build and run Kratos with impossible travel enabled:

```bash
go build -o /tmp/kratos-test .
/tmp/kratos-test -c test-impossible-travel/kratos.yml migrate sql up -e --yes
/tmp/kratos-test -c test-impossible-travel/kratos.yml serve --dev
```

Create a test identity:

```bash
curl -s -X POST 'http://127.0.0.1:4434/admin/identities' \
  -H 'Content-Type: application/json' \
  -d '{"schema_id":"default","traits":{"email":"test@example.com"},"credentials":{"password":{"config":{"password":"TestPassword123"}}},"state":"active"}'
```

Login from New York (baseline):

```bash
FLOW_ID=$(curl -s 'http://127.0.0.1:4433/self-service/login/api' | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
curl -s -X POST "http://127.0.0.1:4433/self-service/login?flow=$FLOW_ID" \
  -H 'Content-Type: application/json' \
  -H 'Cf-Iplatitude: 40.7128' -H 'Cf-Iplongitude: -74.0060' \
  -d '{"method":"password","password":"TestPassword123","identifier":"test@example.com"}'
# Expected: impossible_travel_detected: false
```

Login from London seconds later (should trigger):

```bash
FLOW_ID=$(curl -s 'http://127.0.0.1:4433/self-service/login/api' | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
curl -s -X POST "http://127.0.0.1:4433/self-service/login?flow=$FLOW_ID" \
  -H 'Content-Type: application/json' \
  -H 'Cf-Iplatitude: 51.5074' -H 'Cf-Iplongitude: -0.1278' \
  -d '{"method":"password","password":"TestPassword123","identifier":"test@example.com"}'
# Expected: impossible_travel_detected: true (5570km in seconds)
```

Login from Manchester seconds later (should NOT trigger — dual condition):

```bash
FLOW_ID=$(curl -s 'http://127.0.0.1:4433/self-service/login/api' | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
curl -s -X POST "http://127.0.0.1:4433/self-service/login?flow=$FLOW_ID" \
  -H 'Content-Type: application/json' \
  -H 'Cf-Iplatitude: 53.4808' -H 'Cf-Iplongitude: -2.2426' \
  -d '{"method":"password","password":"TestPassword123","identifier":"test@example.com"}'
# Expected: impossible_travel_detected: false (260km, below 500km threshold)
```

---

## What Is Left To Finish

1. **Webhook / event hook** — trigger a webhook on detection so external systems (SIEM, SOC) can react
2. **Persistence integration test** — test `GetLatestDeviceByIdentity` against a real DB (pattern in `session/test/persistence.go`)
3. **End-to-end test** — test the full `ActivateSession` wiring with a real DB, two logins, verify detection fires
4. **OpenAPI spec update** — add `latitude`/`longitude` to `Device` model and `impossible_travel_detected` to `Session` model
5. **Additional unit tests** — partial nil coords, same location, simultaneous login below 50km, custom thresholds, Haversine edge cases

---

## Future Work

### Current design limitations
The current implementation compares against the single most recent device (`GetLatestDeviceByIdentity`). This catches the most common attack (stolen credentials from a distant location) but has known limitations:

- **Concurrent logins** both read the same "previous" device — pairwise comparison is missed
- **No learning period** — new users are immediately subject to detection (industry standard is 14 days / 10 logins)
- **Single-point comparison** — misses patterns visible across a window of recent logins

The detection logic and wiring are data-source agnostic — replacing the single-device query with a profile-based lookup requires no changes to the algorithm.

### Per-user known-locations profile (industry-standard approach)
Microsoft Entra, Okta, and CrowdStrike maintain a materialized per-user behavioral profile of known locations. This would replace `GetLatestDeviceByIdentity` with a `identity_known_locations` table (identity_id, lat, lon, last_seen_at, login_count). On login: match against known locations within a radius, flag only unfamiliar locations, compare speed against all known locations. Industry providers use a two-tier model: fast synchronous scoring from precomputed profiles + deeper async analysis in a streaming pipeline.

### Other enhancements
- **VPN / corporate IP whitelisting** — `trusted_ip_ranges` config (CIDR), skip check for trusted IPs
- **MFA step-up on detection** — optionally require 2FA when impossible travel is detected
- **Async detection** — move check to a post-login worker to decouple login latency
- **Configurable action policy** — `action: log | flag | mfa_stepup | revoke`
- **GeoIP accuracy metadata** — use Cloudflare `Cf-Ipaccuracy` to dynamically adjust distance threshold
- **Rate limiting / deduplication** — suppress repeated alerts for the same location pair

---

## Where I Used AI Support

I used Claude Code partially with this implementation:

### What AI helped with
- **Scaffolding** — generating migration SQL
- **Haversine formula** — standard math, no reason to write from scratch
- **Test case generation** — producing the unit test structures with realistic coordinates and expected values
- **Industry research** — researching how Microsoft Entra, Okta, Datadog, and CrowdStrike implement impossible travel detection
- **Doc file structuring** — come up with the structure and enhaching each doc section