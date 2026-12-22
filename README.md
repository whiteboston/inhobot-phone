# InhoBot: an iPhone remote for a team of OpenClaw agents

![Home, To-do, and an agent asking for a decision](docs/overview.png)

InhoBot is a SwiftUI iPhone app that connects to an [OpenClaw](https://openclaw.ai) Gateway and lets
one person run a team of agents from their phone:

- **Chats**: one continuous conversation with each agent, with live streaming replies, photos you
  send, and the pictures and files the agents send back. Pin or hide a chat, start a project chat
  with the agent you pick, and open a chat's files.
- **Feed**: everything waiting on you in one list: posts ready for review (videos, swipeable
  carousels), questions agents asked with one-tap answers, spending asks, and batches to approve.
  Filter by area. Swipe a question to talk to its agent about it first.
- **Send back by voice**: dictate what should change; on-device speech recognition, with an
  optional on-device "Tidy up". "Changes you asked for" shows whether each one was done.
- **To-do**: what needs you, what is next, and what an agent already has. Hand one to an agent, or
  have it run on Claude or Codex. Finished ones move to a Done page. Talk sends what you say to the
  Chief of Staff agent (in mock mode it only reaches the sample chat and adds no to-dos).
- **Leads**: a person asking for something is a red card on top of Home, with Call, Text and Email.
- **Digest and Errors**: a daily list of what got done, and what the Tech agent is doing about
  anything that broke.
- **Face ID** on open; every key stays in the Keychain on the device.

It starts in **Mock Gateway** mode: an in-process Gateway that speaks the same protocol with sample
data, so you can try every screen with no Mac, no agents and no account.

## Try it

1. Open `App/InhoBotPhone.xcodeproj` in Xcode 26 or later (the local Swift package is picked up
   automatically).
2. Pick an iPhone simulator and Run. The app opens in Mock Gateway mode.
3. To sign it for a device, choose your own team under Signing & Capabilities and change the bundle
   id (`app.inhobot.phone`) to one of yours.

Command line:

```bash
swift build && swift test            # InhoBotCore: protocol client, chat layer, board models (193 tests, 2 need a live setup and skip)
xcodebuild -project App/InhoBotPhone.xcodeproj -scheme InhoBotPhone \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build
```

## Connect a real OpenClaw Gateway

1. Serve the Gateway privately over Tailscale (`gateway.tailscale.mode: "serve"`), so the phone
   reaches it at `wss://<your-mac>.<your-tailnet>.ts.net`.
2. In the app: Settings → Gateway address → switch to **Live**.
3. The phone shows a device id; approve it on the Mac with `openclaw devices approve <request-id>`.

The app asks only for `operator.read` and `operator.write` (never `operator.admin`). Each agent chat is
the app's own direct session with that agent (`agent:<agentId>:direct:inhobot-phone`).

The Feed, Inbox, Digest, To-do, Leads, Reports and Drop folder read a small owner board that runs
next to the Gateway in the author's own setup; it is not part of this repo. In mock mode those screens use sample data, and the
board client (`Sources/InhoBotCore/Board`) shows the endpoints they expect.

## Architecture

```
SwiftUI views ── AppModel / ChatViewModel (@MainActor, @Observable)
                     │
              GatewayChatService (actor)   roster, history, send, chat events,
                     │                     per-session subscriptions renewed on reconnect
              GatewayClient (actor)        connect.challenge → signed connect → hello-ok,
                     │                     request/response by id, event fan-out, tick watchdog,
                     │                     seq-gap retirement, backoff reconnect, pairing states
              GatewayTransport             URLSessionWebSocketTask (live) | in-process (mock/tests)
                     │
   CredentialStore (injected)              Keychain in the app, in-memory in mock mode and tests
```

Wire behaviour, from the OpenClaw protocol docs and the 2026.12.11 release:

- **Handshake.** Wait for `connect.challenge {nonce, ts}`, then send `connect`
  with `minProtocol = maxProtocol = 4`, `role: "operator"`, scopes
  `operator.read` and `operator.write` (never `operator.admin`), and
  caps `chat-only-assistant-text`, `session-scoped-stream-deltas`, `agent-kind`.
  The `device` proof is Ed25519 over the v3 payload
  `v3|deviceId|clientId|clientMode|role|scopes|signedAt|token|nonce|platform|deviceFamily`,
  with `signedAt` taken from the challenge `ts`. `deviceId` is the SHA-256 hex
  of the raw public key, and the key and signature are base64url. This was
  checked against the release's own `buildDeviceAuthPayloadV3` and
  `verifyEd25519Signature` (see `Scripts/verify-signature-against-openclaw.mjs`).
- **Auth.** On first pairing the app sends a one-time shared Gateway token in
  `auth.token`; with Tailscale identity auth it sends nothing. After
  `hello-ok.auth.deviceToken` it stores that token, sends it as
  `auth.deviceToken` from then on, and deletes the shared token.
  `PAIRING_REQUIRED` pauses with the request ID shown. Auth, scope and
  device-signature rejections pause for a person to act.
  `OPERATOR_ACCESS_DENIED`, `UNAVAILABLE` and rate limits retry with backoff.
- **Requests.** Each RPC gets a UUID `id`, its own deadline (30 s default), and
  a local payload-size check against `hello-ok.policy.maxPayload`. Responses
  can arrive out of order. Pending requests fail when the connection drops and
  are never replayed, except `chat.send`, which the UI may retry with the
  same `idempotencyKey`.
- **Streaming.** `chat` events go through `ChatRunAssembler`: a `message`
  snapshot is authoritative, `replace` sets the whole text, and plain deltas
  append. Payload `seq` values at or below the last one are dropped. A gap in
  the outer connection `seq` retires the connection (after delivering a
  terminal chat event).
- **Reconnect.** Backoff starts at 1 s, doubles, caps at 30 s, with ±20 %
  jitter. On every new connection it re-subscribes open sessions
  (`sessions.messages.subscribe`, same `subscriptionId`), and screens reload
  `chat.history` and adopt `inFlightRun`. A tick watchdog closes the
  connection after 2 × `tickIntervalMs` of silence.
- **Sessions.** Each agent chat is the app's own private chat with that
  agent, `agent:<agentId>:direct:inhobot-phone`, not the agent's main
  session (so it stays free of the
  agent's other channels, heartbeats and job reports). The app creates it with
  `sessions.create` (or adopts it if it exists) before the first history,
  subscribe or send; that needs only `operator.write`. OpenClaw treats a
  `direct:` key as a private direct chat: it loads the agent's rules,
  persona, USER.md and MEMORY.md, and follows the direct-chat reset policy
  (currently 7 days idle). Creating it queues a one-time notice in the
  agent's main session. A global-scope Gateway uses `global`.

## Security

- No tokens or keys in code, tests or logs; tests generate random secrets at runtime.
- The device key and device token are Keychain items (`WhenUnlockedThisDeviceOnly`, Face ID or
  passcode). They never sync or restore to another device.
- Face ID on every fresh launch, and again after a time away you choose in Settings.
- Only `wss://` (or localhost) is accepted. No App Transport Security exceptions.
- Dictation runs on the device only; no audio is saved or sent anywhere. "Tidy up" uses Apple's
  on-device model.
- The app adds no new way to send, post, merge or spend: those stay behind the approval steps
  on the Mac side.

## Layout

```
App/            the iPhone app (SwiftUI views, models, services)
Sources/        InhoBotCore: Gateway protocol client, chat layer, board models, mock Gateway
Tests/          InhoBotCore tests
docs/           screenshots (sample data)
Scripts/        app icon generator; device-signature cross-check against an OpenClaw release
```

## License

MIT. See [LICENSE](LICENSE). The brand names in the sample data (Touches, Pitch Planner, WhiteBoston, NBTX Guide) are not covered by the license.
