# mcp-bridge

A public browser MCP bridge. A static page (for example on GitHub Pages) opens an outbound WebSocket, registers a few JavaScript tools, and shows the visitor a URL plus a prompt. The visitor pastes that prompt into their own agent (Claude Code, Cursor, or any Streamable HTTP client). The agent lists and calls the tools; the bridge forwards each call to the page and the result back.

There is no account and no OAuth. The URL is the capability. The page has to approve the first agent that shows up. The bridge keeps sessions in memory only: one replica, and a restart drops them all.

```
 Browser tab  --wss /page-->  mcp-bridge  <--POST /mcp/<token>--  user's agent
```

TLS for both public sides ends at Traefik. The operator of the bridge can see tool traffic. That is acceptable when the operator is also the person who published the page. See [SPEC.md](SPEC.md) for the protocol and the security requirements.

## Install

From this directory, or with `d.rymcg.tech make mcp-bridge …` from anywhere:

```
make config
make install
```

`make config` asks for the hostname and the page origins. The suggested host is `mcp-bridge.<ROOT_DOMAIN>`. `make install` builds the image on the server from the Dockerfile in this directory. Nothing is pushed to a registry. The image is `scratch`, runs as uid 65532, and has a read-only root filesystem.

Leave HTTP basic auth, OAuth2, and mTLS off. Agents cannot complete a browser login.

`/healthz` is only reachable on the Docker network. Traefik routes `/mcp` and `/mcp/<token>` (with request buffering) and `/page` (no buffering, so the WebSocket upgrade works). Any other path is Traefik's 404.

## Point a GitHub Pages origin at the bridge

Pages send an `Origin` of scheme + host + port, with no path. A site at `https://pages.example.com/synth/` has origin `https://pages.example.com`. Set that on the bridge:

```
d.rymcg.tech make mcp-bridge reconfigure var=MCP_BRIDGE_ALLOWED_ORIGINS=https://pages.example.com
d.rymcg.tech make mcp-bridge install
```

Several origins are a comma-separated list, matched exactly (including a non-default port). There is no wildcard. `.env-dist` ships `https://pages.example.com` only because the variable must be non-empty; it does not match a real site. Replace it before you install.

The demo does not point at a real bridge. Open it with `?bridge=wss://bridge.example.com/page`, or type that URL into the field on the page. When you open the copy the bridge serves at `/demo/` (`BRIDGE_DEV=true`), the field starts as that host's `/page`.

The demo is `demo/`. Publish that directory (it includes the built `mcp-bridge-client.js`). Rebuild the bundle from `client/` with `npm install && npm run build` after changing the library.

## Configuration

`.env-dist` is the full list. The names there are `MCP_BRIDGE_*`; compose maps them to `BRIDGE_*` inside the container. The ones you will actually change:

| Variable | Default | Role |
|---|---|---|
| `MCP_BRIDGE_TRAEFIK_HOST` | `bridge.example.com` | Public hostname. The wizard suggests `mcp-bridge.$ROOT_DOMAIN`. |
| `MCP_BRIDGE_ALLOWED_ORIGINS` | `https://pages.example.com` | Page origins allowed to open `/page`. Required. The default is a placeholder. |
| `MCP_BRIDGE_ALLOW_LOOPBACK_ORIGINS` | `false` | Also allow `http://localhost`, `http://127.0.0.1`, and `http://[::1]` on any port. |
| `MCP_BRIDGE_AGENT_ALLOWED_ORIGINS` | empty | Origins allowed to send `Origin` to `/mcp`. Empty refuses every browser `Origin`. Non-browser agents send none. |
| `MCP_BRIDGE_AGENT_CORS_ORIGINS` | empty | CORS for a browser-based MCP client. Set this to the same list as the agent origins if you enable it. |
| `MCP_BRIDGE_AGENT_URL_TOKEN` | `true` | `false` puts the token only in `Authorization: Bearer`. Prefer that if Traefik access logs keep paths. |
| `MCP_BRIDGE_REQUIRE_APPROVAL` | `true` | The page must Allow the first agent fingerprint. |
| `MCP_BRIDGE_SESSION_TTL_S` | `28800` | Absolute session lifetime (8 hours). |
| `MCP_BRIDGE_IDLE_TIMEOUT_S` | `3600` | Idle timeout. |
| `MCP_BRIDGE_LOG_LEVEL` | `info` | `debug` still does not log secrets or bodies. |

Every limit from [SPEC.md](SPEC.md) section 12 is in `.env-dist` with the same `MCP_BRIDGE_` prefix. Startup checks the required variables and that `UNPAIRED_IDLE ≤ IDLE ≤ SESSION_TTL`, and exits 2 with a message when they are wrong.

## Local pages

`MCP_BRIDGE_ALLOW_LOOPBACK_ORIGINS` defaults to false. Set it to `true` to also accept page origins `http://localhost:<any port>`, `http://127.0.0.1:<any port>`, and `http://[::1]:<any port>` (the port may be omitted when it is the scheme default). Every other origin is still an exact match. `https://localhost` is not covered by the flag.

The Origin check only stops other websites in a browser. The capability token and the page's Allow button are the real boundary, and a non-browser client can send any Origin it wants. With the flag on, any page the user's browser loads from their own machine — a local dev server, or another project on localhost — can open `/page`. Leave it off on a bridge other people can reach.

The tighter alternative is a hosts-file name, for example `bridge-dev.test` pointing at `127.0.0.1`. Serve the page there and add that exact origin (`http://bridge-dev.test:8080`) to `MCP_BRIDGE_ALLOWED_ORIGINS`. Keep the loopback flag false.

## Security

- The page secret (resume) and the agent token (calls) are different 256-bit values. The page stores the secret in `sessionStorage` only.
- Unknown, revoked, expired, and malformed tokens all get the same HTTP 404 body.
- Logs never include tokens, page secrets, tool arguments, or tool results. A path is written as `/mcp/<redacted>`.
- Traefik access logs are global to Traefik. This app cannot strip `RequestPath` from them. If those logs are on, set `MCP_BRIDGE_AGENT_URL_TOKEN=false` so the path is only `/mcp`, and send `Authorization: Bearer`.
- The bridge caps frames, bodies, arguments, results, tools, and request rates. Traefik adds its own rate limit, in-flight limit, and body buffer on `/mcp`.
- Approving a second agent displaces the first. The displaced fingerprint is denied until you rotate the key. Rotate also clears the approval.
- The approval fingerprint includes the agent's IPv4 /24 (IPv6 /48). An agent behind rotating egress addresses or a NAT pool that crosses a /24 looks like a new agent, and the page asks you to Allow again. That was seen in testing. The token is still valid; click Allow, or rotate if you want to drop the old approval.

## Hosted pool

Off by default. See [SPEC-hosted-agents.md](SPEC-hosted-agents.md). On the workstation:

```
make keygen
make mint-invite app=synth budget=50k ttl=7d
make hash-secret secret='a long random string'
make revoke-invite jti=THE_JTI db=/path/hosted.db
```

Put the printed public key in `MCP_BRIDGE_INVITE_PUBKEY`, the hash in `MCP_BRIDGE_WORKER_AUTH_HASH`, and set `MCP_BRIDGE_HOSTED_POOL=true` and `MCP_BRIDGE_HOSTED_DB=/data/hosted.db`. The hosted compose override then mounts a volume at `/data`. Back that volume up. The private key stays in `invite.key` and never goes in the container. Workers are the separate [mcp-agent-pool](../mcp-agent-pool#readme) app. They dial out. The page reads `#invite=` and keeps the redemption secret in `localStorage`.

## Client library

`client/` is `@enigmacurry/mcp-bridge-client` (ESM, no runtime dependencies). The page calls `connectBridge({ url, app, tools })` from a button click. If this tab already has a session in `sessionStorage`, the demo resumes without another click. Tool arguments are checked against `inputSchema` before `execute`. A tool with `consequentialHint: true` asks the user first.

```
cd client && npm install && npm test && npm run build
```

## Tests

```
make test          # go test ./...
make test-e2e      # verbose fake page + fake agent
make test-client   # vitest
./test/e2e.sh      # same story as test-e2e
```

The e2e test logs a page registering, an agent being approved, and a tool call coming back.

## Troubleshooting

| What you see | What it means |
|---|---|
| HTTP 426 `unsupported_protocol` | The page did not offer the `bridge.v1` WebSocket subprotocol. |
| HTTP 403 `origin_not_allowed` on `/page` | The page origin is not in `MCP_BRIDGE_ALLOWED_ORIGINS`. `Origin: null` is refused. |
| HTTP 403 on `/mcp` | The request carried an `Origin` header and it is not in `MCP_BRIDGE_AGENT_ALLOWED_ORIGINS`. |
| HTTP 429 `too_many_sessions` | The global or per-IP session cap is full. A resume from an IP that still has a disconnected session is allowed. |
| HTTP 429 with JSON-RPC `-32000` | The agent or the IP exceeded a request budget. |
| Resume fails and the page shows a new key | The bridge restarted, the grace window passed, or the page secret did not match. The old agent URL is dead. |
| "The page is not open" | The tab is closed or still reconnecting. Reopen it. |
| "Waiting for the user to approve" | Click Allow on the page, then retry the tool. |

A restart or image upgrade drops every session. Pages reconnect, get `resume_failed`, and show a new key. Do not run more than one replica.
