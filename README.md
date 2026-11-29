# Teleport

A minimal 1:1 calling app: two phones pair with a 6-character code or an
invite link, check four safety words, then message, talk and video call.
Built with [Mob](https://hexdocs.pm/mob), which runs Elixir on the phone,
[mob_webrtc](https://github.com/GenericJam/mob_webrtc) and
[mob_camera](https://github.com/GenericJam/mob_camera).

It is a trial build, iPhone and Android phones in portrait.

## Install

- **Android:** download `teleport.apk` from the
  [latest release](https://github.com/GenericJam/teleport/releases/latest)
  and open it on the phone (allow installs from your browser or file app when
  Android asks).
- **iPhone:** join the beta on TestFlight:
  https://testflight.apple.com/join/3njhswzx (install Apple's TestFlight app
  when asked).

## How it works

- **Pairing.** One phone creates an invite and shares the code or link; the
  other joins with it. A small Cloudflare Worker (`server/`) hands out codes
  and passes the WebRTC connection setup between the two phones. It never
  sees a message or a call.
- **Connection.** The phones connect with WebRTC, directly when the network
  allows and through a Cloudflare TURN relay when it doesn't. The relay
  forwards encrypted packets it cannot read.
- **Safety words.** Both phones derive four words from the two connections'
  DTLS certificate fingerprints. If the words match on both screens, nobody
  is in the middle. The words stay the same for the same two phones.
- **Messages and calls.** Messages travel over a WebRTC data channel with
  delivery receipts; calls are Opus audio, and either side can turn on its
  camera (H264 from the phone's hardware encoder, front or back). Chat
  history is off by default and, when turned on, stays on the phone.

## Repository

| Path | What |
|---|---|
| `app/` | The Mob app for iOS and Android (Elixir; `lib/teleport/`). |
| `server/` | Signaling Worker: Durable Object rooms, TURN credentials, rate limits. |
| `docs/contracts.md` | Signaling protocol, data-channel messages and app flow. |

## Building

- **App:** needs Elixir/OTP (see `app/.tool-versions`), Zig, Xcode and the
  Android NDK, as for any Mob app. From `app/`: `mix deps.get`, then
  `mix mob.deploy --native` for a connected phone or simulator,
  `mix test` for the host tests.
- **Server:** from `server/`: `npm install`, `npm test`, and
  `npx wrangler deploy` with the TURN key secrets set (see
  `server/README.md`).

## License

[MIT](LICENSE). Bundled fonts (Inter, Space Grotesk, JetBrains Mono) are under the
SIL Open Font License 1.1 (`app/priv/fonts/OFL.txt`).
