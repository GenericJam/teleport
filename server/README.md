# Teleport signaling Worker

Coordinates 1:1 Teleport calls: hands out call codes, serves the join page
the QR code points at, and relays WebRTC signaling between the two phones.
Media never touches it; the phones connect peer to peer (via Cloudflare
Realtime TURN when they must).

Deployed at **https://teleport.teleport-signal.workers.dev** (the app's
`:teleport, :signal_url`).

## Endpoints

| Route | Result |
|---|---|
| `POST /rooms` | `201 {"code":"K7Q2MX","join_url":"https://<host>/j/K7Q2MX"}`; `429` over the per-IP limit. |
| `GET /j/<CODE>` | HTML join page in the app's look (dark, mint accent; no external fonts or scripts): the code, an "Open in Teleport" button to `teleport://join/<CODE>`, an automatic redirect attempt, install note. `404` if `<CODE>` can't be a code. |
| `GET /rooms/<CODE>/ws` | WebSocket upgrade into the room. `404` unknown/expired code, `409` room full (2 peers, both pinged within 30 s), `426` not an upgrade, `429` over the per-IP limit. |

Codes are 6 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`, case-insensitive
on input, and expire 24 h after creation.

The message protocol (welcome/roles/`peer_present`, `peer_joined`,
`peer_left`, `signal`, `bye`, `ping`/`pong`, `error`, stale-slot eviction) is
specified in
[`docs/contracts.md` §1](../docs/contracts.md). Implementation notes beyond
the contract:

- Text frames only, at most 64 KiB (UTF-8) each; anything else gets
  `{"type":"error","reason":...}` and the connection stays open.
- A `signal` sent while the other peer is absent is dropped (logged).
- Only the exact frame `{"type":"ping"}` is answered by the runtime without
  waking the object; other spellings are answered by the object. Either
  counts as the socket's last ping for stale-slot eviction.
- Every stale socket (last ping, or accept time if it never pinged, more
  than 30 s old) is closed with `4000 "stale"` before the new connection
  takes the free slot.
- Rate limits use the Workers Rate Limiting binding (`ratelimits` in
  `wrangler.jsonc`), keyed on `CF-Connecting-IP`: `CREATE_LIMITER` 20/60 s
  for `POST /rooms`, `JOIN_LIMITER` 30/60 s for WebSocket upgrades to a
  well-formed code (each join that gets a slot mints TURN credentials, so
  this also bounds issuance). Counts are approximate and per Cloudflare
  location. Tests send a fresh `CF-Connecting-IP` per request except where
  they test the limits.
- If TURN credential generation fails (missing secrets, HTTP error, timeout
  after 5 s, unusable body), the welcome carries
  `[{"urls":["stun:stun.cloudflare.com:3478"]}]` and the failure is logged.

## Layout

- `src/index.ts` — routing, room creation.
- `src/room.ts` — `Room` Durable Object (one per code, SQLite-backed, WebSocket
  Hibernation API, 24 h alarm that closes sockets and deletes state).
- `src/turn.ts` — Cloudflare Realtime TURN `generate-ice-servers` call.
- `src/join_page.ts`, `src/code.ts` — join page HTML, code alphabet.
- `test/` — vitest in the Workers runtime (`@cloudflare/vitest-plugin`); TURN is mocked.
- `scripts/e2e.mjs` — live check against a deployment.

## Develop and test

```sh
npm install
npm test            # vitest in workerd
npm run typecheck
npm run dev         # wrangler dev on :8787, secrets from .dev.vars
npm run types       # regenerate worker-configuration.d.ts after editing wrangler.jsonc
```

`.dev.vars` (gitignored) holds `TURN_KEY_ID=` and `TURN_KEY_API_TOKEN=` for
local dev. Tests override both with placeholders, so they never call the real
TURN API.

## Deploy

```sh
npx wrangler deploy
node scripts/e2e.mjs https://teleport.teleport-signal.workers.dev
```

The e2e script creates a room, connects two clients, checks roles and
`peer_present`, TURN entries (prints URL schemes and whether
username/credential are present, not the values), relays an offer and a
candidate, and checks 404/409, ping, `peer_left`, `bye`, and stale-slot
eviction (it waits 33 s for a silent guest to go stale while the host pings).

Account: genericjam@gmail.com (`account_id` in `wrangler.jsonc`).

## Secrets and rotation

`TURN_KEY_ID` and `TURN_KEY_API_TOKEN` come from a TURN key in the Cloudflare
dashboard (Realtime → TURN). They live only in `.dev.vars` and as Worker
secrets. Set or rotate them without echoing the values:

```sh
# after updating .dev.vars with the new key
for k in TURN_KEY_ID TURN_KEY_API_TOKEN; do
  awk -v k="$k" 'index($0, k"=")==1 {printf "%s", substr($0, length(k)+2)}' .dev.vars \
    | npx wrangler secret put "$k"
done
npx wrangler secret list
```

`wrangler secret put` deploys a new version immediately. To rotate without a
gap, create the new TURN key, put both secrets, run the e2e check, then delete
the old key in the dashboard. Credentials already handed out stay valid until
their 2 h TTL ends or their key is deleted.

## Free-tier notes

- Workers Free: 100,000 requests/day (each `POST /rooms`, join page view and
  WebSocket upgrade is one request).
- Durable Objects Free (SQLite backend only): 100,000 requests/day and
  13,000 GB-s duration/day. Incoming WebSocket messages count as requests
  (20 messages bill as one). Hibernation means an idle room (both phones
  connected, nobody signaling) accrues no duration, and pings answered by the
  auto-response don't wake it.
- Cloudflare Realtime TURN: first 1,000 GB/month free, then $0.05/GB. There
  is **no automatic stop** at the free allowance; relayed calls past it are
  billed. Watch usage in the dashboard when trials grow.
