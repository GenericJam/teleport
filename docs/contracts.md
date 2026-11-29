# Teleport — shared contracts

Teleport: a minimal 1:1 call app on Mob. Two-way voice, video and text,
phones connected peer to peer (WebRTC via mob_webrtc / ex_webrtc on device).
Coordination: a Cloudflare Worker + one Durable Object per call code; codes
are shared via WhatsApp (Mob.Share) as a code plus a join link.
Repo: ~/code/teleport (server/, app/).
Beads: `bd` in ~/code/teleport.

## 1. Signaling service (Cloudflare Worker, server/)

Host: `https://teleport.<account-subdomain>.workers.dev` (final URL comes
from the deploy; the app reads it from config `:teleport, :signal_url`).

* `POST /rooms` → `201 {"code":"K7Q2MX","join_url":"https://<host>/j/K7Q2MX"}`.
  Code: 6 chars from `23456789ABCDEFGHJKMNPQRSTUVWXYZ` (no 0/O/1/I/L).
  Codes expire 24 h after creation (Durable Object alarm deletes state).
* `GET /j/<CODE>` → small HTML page: big "Open in Teleport" button
  linking `teleport://join/<CODE>` (and an automatic redirect attempt),
  the code in large type, and a note on how to install the test build.
  This is the invite link the app shares, so the other phone can open it
  from a message.
* `GET /rooms/<CODE>/ws` (WebSocket upgrade) → the room. `404` for an
  unknown or expired code, `409` when two peers are already in it.
  Codes are case-insensitive on input; the server upper-cases.
* Rate limits, per client IP (`CF-Connecting-IP`) and per Cloudflare
  location, approximate: `POST /rooms` 20 per 60 s; WebSocket joins
  (which also mint the TURN credentials) 30 per 60 s, counting every
  upgrade to a well-formed code, 404/409 included. Over the limit: `429` with
  `Retry-After: 60` and `{"error":"rate_limited","reason":"..."}`, checked
  before the room or TURN is touched.

Messages are JSON text frames.

Server → client:
* `{"type":"welcome","role":"host"|"guest","peer_present":true|false,"ice_servers":[...]}` on connect.
  `peer_present` says the other slot is already connected (a reconnecting
  peer joins a room the other never left).
  The first peer to connect is `host`, the second `guest` (a host that
  reconnects while the guest is still there gets `host` back if its slot is
  free; keep it simple: the slot that is free).
  `ice_servers` is Cloudflare Realtime TURN's `generate-ice-servers`
  response list (`[{urls: [...], username, credential}, ...]`, STUN + TURN),
  TTL 2 h (an allocation drops when its credential expires, so this
  bounds the wait for the peer plus the call). If TURN credential
  generation fails, send `[{"urls":["stun:stun.cloudflare.com:3478"]}]` and log.
* `{"type":"peer_joined"}` to the peer already in the room when the other
  connects. `{"type":"peer_left","reason":"bye"|"disconnected"}` when the
  other goes away: `"bye"` when it sent `{"type":"bye"}` (a real
  departure); `"disconnected"` when its socket closed, errored or was
  evicted as stale without a bye (signaling loss only: its WebRTC
  connection may still be up, so keep an established call).
* `{"type":"signal","data":<object>}` relayed verbatim from the other peer.
* `{"type":"error","reason":"..."}` for a malformed message (then ignore it).
* `{"type":"pong"}` in reply to `{"type":"ping"}` (WebSocket auto-response,
  so it doesn't wake the object).
* Stale slots: clients ping every 10 s. A socket is stale when its last
  ping (getWebSocketAutoResponseTimestamp, or the socket's accept time if it
  never pinged) is older than 30 s. A connect first evicts every stale
  socket (close 4000 "stale"), then takes the free slot, so it gets `409`
  only when both slots hold live sockets. A reconnect into a room whose
  only occupant is stale (usually its own old socket) gets `host` with
  `peer_present: false`. A remaining live peer gets
  `peer_left` (`"disconnected"`) then `peer_joined`.

Client → server:
* `{"type":"signal","data":<object>}` → relayed to the other peer only.
  `data` is one of (MobWebrtc's JSON-shaped maps):
  `{"kind":"offer","description":{"type":"offer","sdp":"..."}}`,
  `{"kind":"answer","description":{"type":"answer","sdp":"..."}}`,
  `{"kind":"candidate","candidate":{...}}`.
* `{"type":"bye"}` → relayed as `{"type":"peer_left","reason":"bye"}` to the
  other; server closes the sender.
* `{"type":"ping"}`.

Call flow: host creates the room (POST), connects, waits. Guest connects
(code typed, or teleport://join/CODE link). Server sends `peer_joined` to
host. Host creates the offer; guest answers; both trickle candidates.
The host is always the offerer: it offers on `peer_joined`, and a host that
rejoins with `peer_present: true` offers right away. A guest, joining or
rejoining, only answers.

Secrets: `TURN_KEY_ID`, `TURN_KEY_API_TOKEN` (in server/.dev.vars locally,
gitignored; `wrangler secret put` for production). Never log or commit them.
TURN API: `POST https://rtc.live.cloudflare.com/v1/turn/keys/$TURN_KEY_ID/credentials/generate-ice-servers`,
`Authorization: Bearer $TURN_KEY_API_TOKEN`, body `{"ttl": 7200}`.

## 2. mob_webrtc additions (~/code/mob_webrtc)

Data channels (text):
* `MobWebrtc.create_data_channel(peer, label, opts \\ []) :: {:ok, ref} | {:error, term}`
  (ordered, reliable by default).
* `MobWebrtc.send_data(peer, ref, binary, type \\ :string) :: :ok | {:error, term}`.
* Owner events: `{:mob_webrtc, peer, {:data_channel, %{ref: ref, label: label}}}`
  (a channel the remote side opened), `{:mob_webrtc, peer, {:data_channel_state, ref, :connecting | :open | :closing | :closed}}`,
  `{:mob_webrtc, peer, {:data, ref, binary}}`.
* Host creates channel `"tp"` (ordered, reliable) before its offer; guest
  learns it from `{:data_channel, ...}`. Messages are UTF-8 JSON, one object
  each; ignore unknown `type`s:
  | `type` | Fields | Meaning |
  |---|---|---|
  | `hello` | `name`, `app` (version) | Sent once when the channel opens |
  | `msg` | `id` (uuid), `text` (≤ 4,000 chars), `ts` (unix ms) | Chat message |
  | `ack` | `id` | Message received → sender shows "Delivered" |
  | `call` | `action`: `start-voice` \| `accept` \| `decline` \| `end` | Voice call state |
  | `media` | `muted` (bool), `camera` (bool) | The sender's mic is muted / camera is on. Sent on every change of either. An app from before video sends no `camera`: read it as `false`. A `camera: true` outside an active call is ignored, and both reset to off when a call ends |
  | `bye` | — | Leaving; close cleanly |

Two-way audio on one connection:
* Host `add_track(peer, :audio)` before the offer. Guest, after
  `set_remote_description(offer)`, `add_track(peer, :audio)` must reuse the
  offered transceiver so the answer is sendrecv.
* Each side starts one `MobWebrtc.Audio` once the remote audio track is known
  and the connection is `:connected`:
  `MobWebrtc.Audio.start_link(peer: p, send_track: local, receive_track: remote, source: :mic)`
  (preset `:voice`: echo cancellation).

Two-way video on the same connection (no renegotiation to turn it on):
* Both peers start with `MobWebrtc.start_peer(video_codec: :h264, ...)`:
  H264 packetization mode 1 only, what `send_h264/4` sends.
* Host `add_track(peer, :video)` after its audio track, before the offer;
  guest, after `set_remote_description(offer)`, `add_track(peer, :video)`
  after its audio track (reuses the offered video transceiver: sendrecv).
* Sending: in an active call, with the camera permission, the app starts
  `MobCamera.start_video_stream(facing: :front, width: 480, height: 640,
  fps: 24, bitrate: 800_000)` (portrait, H264 Constrained Baseline) and
  sends each `{:camera, :video_frame, %{bytes: au, timestamp_ms: t}}` with
  `MobWebrtc.send_h264(peer, video_track, au, t)`; a
  `{:keyframe_request, video_track}` from the peer (RTCP PLI) calls
  `MobCamera.request_keyframe/0`; flip is `MobCamera.set_video_facing/1`
  (no restart). Camera off is `MobCamera.stop_video_stream/0` plus a
  `media` message. Every end of a call stops the camera: hang-up, the peer
  leaving, a failure, the app going to the background, leaving the session.
* Receiving: while a call is active and the remote video track is known,
  `MobWebrtc.Video.start_link(peer: p, track: remote, view: :remote_video)`
  decodes into the `MobWebrtc.VideoView` with id `:remote_video` (it asks
  for keyframes itself).

## 3. App (~/code/teleport/app), name "Teleport", bundle id com.genericjam.teleport

Look and screens follow the owner's design handoff:
/Users/kevin/Downloads/teleport-handoff/ — `docs/DESIGN.md`,
`design/tokens.json`, `docs/SCREENS.md` and the mockups in
`design/screens/*.dc.html` (inline styles: exact sizes, colours, copy).
Use the design only; its BRIEF/PROTOCOL/CLAUDE.md describe a serverless
QR-code protocol that we are NOT building. No QR codes at all in v1.

Our flow mapped onto the design's screens:
1. **Home** (Main): wordmark + settings button, headline, **Create invite**
   (→ POST /rooms → Share invite), **Join with a code** (→ Enter code),
   Recent peers (local only; Re-pair → new invite; hidden when empty).
   Footer copy must be true for this architecture: e.g. "No account.
   End-to-end encrypted." (calls may go through a TURN relay, which can't
   read them; don't claim "no relay").
2. **Share invite** (Invite, without the QR): the 6-char code large in mono,
   **Copy** (+ "Copied" toast), **Share via another app** (Mob.Share.text with
   the join_url and code), and a waiting state ("Waiting for them to join…");
   when the guest joins, go to Verify automatically. No "step 2 / get their
   reply" — the server carries the reply.
3. **Enter code** (Join, paste mode only, no scanner): code field (mono),
   **Paste from clipboard**, inline validation (6 chars from the code
   alphabet, or a join URL / teleport://join/ link containing one), **Join**.
   `teleport://join/CODE` links land here pre-filled and join immediately.
4. **Verify**: "Connected" + the four safety words derived from both DTLS
   fingerprints (SHA-256 over "teleport-sas-v1|" + the two `a=fingerprint`
   values sorted and joined with "|"; first 44 bits → 4 × 11-bit indices
   into the bundled BIP-39 English wordlist). Details rows: Route ("Direct
   peer-to-peer", "Local network" when both selected candidates are host,
   "Relayed (TURN) · still encrypted" when a relay candidate is selected),
   Encryption "DTLS-SRTP". **The words match** → Chat; **They don't match —
   disconnect** → bye + Home with a note.
5. **Chat**: header with back (asks "End session?"), avatar initials, name
   (from `hello`), status ("Direct · encrypted" / "Relayed · encrypted" /
   "Reconnecting…" / "Disconnected"), voice-call button (video button hidden:
   video starts from a call). Bubbles per design, "Delivered" from `ack`.
   Composer without the attach button. Peer-left banner + Re-pair. During a
   call, a "Return to call" bar under the header goes back to Video (a camera
   on either side) or Voice.
6. **Voice call** (Voice): starting a call sends `call start-voice`; the
   other side gets an in-app "{name} is calling — Join / Decline" sheet.
   Mute, Speaker, Video, End; mono timer; RTT pill from stats if available.
   Video (enabled once the call is active) opens Video with this phone's
   camera on; the other phone's camera coming on opens Video too. Microphone
   permission is asked at the first call, not at pairing; camera permission
   when the camera is first turned on.
   **Video call** (Video): remote video fills the screen (aspect-fill), top
   bar (name, mono timer, route pill), self-view PiP top right 108 × 156
   (`MobCamera.PreviewView`), bottom bar mic / camera / flip / chat (→ Chat,
   the call carries on) / end; toggled-off mic or camera inverts to the light
   background. Remote camera off: their avatar and name instead of video.
   Camera permission refused: "Camera access is off" (icon, title, one
   sentence, Open Settings; or continue without the camera).
7. **Settings**: display name, keep chat history (off by default; local
   only), clear recent peers, about (honest privacy note adapted to this
   architecture).

Fonts: Space Grotesk, Inter, JetBrains Mono (SIL OFL), bundled. Icons:
one 2 px stroke line set. Touch targets ≥ 44 pt; every icon-only button has
an accessibility label. URL scheme `teleport`. Signaling client: WebSocket
from the device BEAM (Mint.WebSocket over :ssl), ping every 10 s.
Foreground only (no background audio / CallKit in this phase).
