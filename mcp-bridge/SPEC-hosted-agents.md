# mcp-bridge hosted agent pool and signed invite URLs

Status: **implemented** behind `BRIDGE_HOSTED_POOL` (default false). Bring-your-own-agent (BYO) mode in [SPEC.md](SPEC.md) stays in memory and does not open the database. This addendum is the behavior of that optional pool.

"MUST", "MUST NOT", "SHOULD", and "MAY" are used as in RFC 2119.

Hostnames below are examples (`bridge.example.com`, `app.example.com`). They are not a deployment.

---

## 1. Summary

A visitor can still paste a capability URL into their own agent. This addendum adds a second path: the operator runs the agent.

The page asks the bridge for a hosted run. The bridge checks a **signed invite**, mints the agent token itself, and queues a job. A worker process, which the operator runs separately, dials **out** to the bridge, takes the job, and speaks MCP at `https://bridge.example.com/mcp/<agent_token>` like any other agent. The page shows the conversation through two new WebSocket messages, `chat.user` and `chat.agent`.

The invite is how the operator says "this link may spend this much of my model budget." It is an Ed25519-signed blob. The bridge has only the public key. The private key can stay offline.

Two decisions are fixed:

1. **An invite locks to the browser that redeems it, not to an IP address.** The first successful redemption returns a redemption secret. The page stores that secret in `localStorage` and sends it on every later use. A copied link, without that secret, does not work. IP prefixes are logged and MAY be flagged. They MUST NOT accept or reject a redemption.
2. **SQLite holds the hosted-pool ledger** (redeemed invite ids, secret hashes, remaining budget, revocations, job rows). Restarts MUST NOT make a spent invite valid again. BYO mode does not open the database. When the pool is off, the bridge is the same stateless process as today.

## 2. What stays the same

- Page socket: `wss://bridge.example.com/page`, subprotocol `bridge.v1`, origin allowlist unchanged.
- BYO agents still use `/mcp/<agent_token>` and still need the page's Allow click (SPEC.md section 10).
- The bridge still does not speak to an agent through an inbound connection the agent hosts. Workers dial the bridge.
- One bridge replica. The pool does not add horizontal scaling.
- Tool traffic is still visible to the operator. No end-to-end encryption.

## 3. Components

| Piece | Runs where | Talks to |
|---|---|---|
| Page | visitor's browser, static host such as `https://app.example.com` | outbound WebSocket `/page` only |
| `mcp-bridge` | one container behind Traefik | page, workers, SQLite on a volume when the pool is on |
| `mcp-agent-pool` | a separate d.rymcg.tech app (not built in this design) | outbound WebSocket `/worker`; outbound HTTPS to the model API; MCP client to the bridge's `/mcp/<token>` |
| Invite minter | operator workstation | offline Ed25519 private key; does not need to reach the bridge to mint |

The pool app is intentionally not inside the bridge process. The bridge queues and accounts. The worker runs the model loop. The bridge never opens a connection to a worker.

```
 Page --wss /page--> mcp-bridge <--wss /worker-- mcp-agent-pool --HTTPS--> model API
                         |                         |
                         +---- HTTPS /mcp/<token> -+
                         |
                      SQLite (hosted ledger only)
```

## 4. Enabling the pool

The pool is off unless all of the following are set:

| Env var | Meaning |
|---|---|
| `BRIDGE_HOSTED_POOL` | `true` to enable. Default `false`. |
| `BRIDGE_INVITE_PUBKEY` | Ed25519 public key, 32 bytes, base64url. The bridge verifies invites with this and never sees the private key. |
| `BRIDGE_WORKER_AUTH_HASH` | SHA-256 of the worker bearer secret. Compared in constant time. |
| `BRIDGE_HOSTED_DB` | Path of the SQLite file. Empty when the pool is off. |
| `BRIDGE_HOSTED_MAX_CONCURRENT` | Jobs in state `running` at once. Default 2. |
| `BRIDGE_HOSTED_MAX_QUEUE` | Jobs waiting. Default 20. Extra requests get `pool_full`. |

d.rymcg.tech names: `MCP_BRIDGE_HOSTED_POOL`, and the same `MCP_BRIDGE_` prefix for the rest. A compose profile `hosted` mounts a named volume at the database path and sets `BRIDGE_HOSTED_POOL=true`. Without that profile there is no volume and no database file. `make install` of a BYO-only bridge does not create one.

If `BRIDGE_HOSTED_POOL=true` and the public key or database path is missing, the process exits 2 at startup. If the pool is false, a `hosted.request` on the page socket gets `error` code `hosted_disabled` (non-fatal).

## 5. Operator config, not page config

The system prompt, model name, temperature, and which tools the model may see are an **agent profile** owned by the operator. The page MUST NOT send a system prompt. The invite names a profile id (`default`, `synth`, …). The pool app loads that profile from its own config (env or a file shipped with `mcp-agent-pool`). The bridge checks that the profile id matches `^[a-z0-9][a-z0-9-]{0,63}$` and forwards the id to the worker. Unknown profiles are the worker's problem: it fails the job with `unknown_profile` rather than inventing a prompt.

Tool limits in the profile (max calls per turn, denylist of tool names) are enforced by the worker. The bridge still enforces the existing frame, argument, and result caps on every forwarded call.

## 6. Signed invites

### 6.1 Minting

On the workstation, with the private key only there:

```
make mint-invite app=synth profile=default budget=50k ttl=7d
```

`budget=50k` means 50000 model tokens. Optional flags: `turns=40`, `minutes=30`, `redemptions=1` (the default). The command prints one compact token and does not contact the bridge.

Suggested compact form, three base64url segments without padding, separated by `.`:

```
base64url(header) || "." || base64url(payload) || "." || base64url(sig)
```

Header: `{"alg":"Ed25519","typ":"mcp-bridge-invite","v":1}`.

Payload claims:

| Claim | Meaning |
|---|---|
| `jti` | Unique id, 128-bit, base64url. The revocation and redemption key. |
| `app` | Page app id. MUST equal the session's `app`. |
| `profile` | Operator profile id. |
| `budget` | Object: `tokens` (int), `turns` (int), `minutes` (int). Any field MAY be omitted; an omitted field is unlimited for that dimension. |
| `iat` | Issued-at, unix seconds. |
| `exp` | Expiry, unix seconds. `ttl=7d` sets `exp = iat + 7 days`. |
| `max` | Max distinct browser bindings. Default 1. |

`sig` is Ed25519 over the ASCII bytes `header_b64 || "." || payload_b64`.

The bridge rejects `alg` other than `Ed25519`, `v` other than 1, a payload larger than 4096 bytes, and any claim it does not understand that is required for a decision. Unknown extra claims are ignored so a later minter can add fields.

### 6.2 Delivery

The operator (or the page's own site, if the operator embeds a token per visitor) puts the token in the URL **fragment**:

```
https://app.example.com/synth/#invite=<token>
```

Fragments are not sent in HTTP requests, `Referer`, or static-host access logs. The page reads `location.hash`, then SHOULD remove the fragment with `history.replaceState` so a later copy of the address bar does not include it. The page keeps the token in memory and, after redemption, relies on the redemption secret in `localStorage` rather than on the fragment.

### 6.3 Verification

On `hosted.request` the bridge:

1. Parses and checks the signature with `BRIDGE_INVITE_PUBKEY`. Failure → `bad_invite`. No database write.
2. Checks `exp` against the bridge clock. Failure → `expired`.
3. Checks `app` equals the page session's app. Failure → `app_mismatch`.
4. Checks `jti` against the revocation list. Failure → `revoked`.
5. Applies the redemption rules in section 7.

Verification failure is a non-fatal WebSocket `hosted.error`. It does not close the page socket and does not affect a BYO agent token on the same session.

## 7. Lock to the browser, not the IP

### 7.1 Why not IP

A hard lock on the client IP, or on the /24 or /48 prefix, does not mean "this person." Mobile networks renumber. Carrier-grade NAT puts many people in one prefix. IPv6 privacy addresses change inside a prefix and sometimes across prefixes. A laptop on home Wi-Fi and then on a phone hotspot is one person and two prefixes. A café NAT is many people and one prefix. Rejecting on prefix change locks out the legitimate visitor. Accepting an entire prefix lets anyone behind that NAT reuse a stolen link.

The invite is a bearer token until it is bound. After it is bound, the binding is a secret the browser stores, which travels with that browser profile and not with the network.

### 7.2 First redemption

If `jti` is not in the ledger:

- Require `redemption_count` would become 1, which is ≤ `max`.
- Mint `redemption_secret`: 256-bit, base64url, from `crypto/rand`.
- Store only `sha256(redemption_secret)`. Compare later with `crypto/subtle`.
- Store the claims, `exp`, remaining budget (a copy of the signed budget), and the redeemer’s IP prefix as a soft signal.
- Return the plaintext secret **once**, in `hosted.accepted`. The bridge cannot show it again.

The page writes `localStorage["mcp-bridge-invite:" + jti] = redemption_secret`. This is `localStorage` on purpose. `sessionStorage` dies with the tab, and the visitor should be able to close the tab and come back in the same browser. A different browser, or a private window with an empty store, does not have the secret.

### 7.3 Later use

A later `hosted.request` for the same `jti` MUST include `redemption_secret`. The bridge hashes it and compares to the stored hash.

- Match, and this binding is one of the bindings already issued: not a new redemption. Reconnect, resume the job or queue a new turn, under the remaining budget.
- Missing or wrong secret: `redeemed` if `max` bindings already exist, otherwise the bridge MAY issue another binding until `max` is reached. Default `max` is 1, so a second browser gets `redeemed`.
- A copied fragment, with no secret, is useless after the first redemption.

Reconnects do not reset the budget. They spend the same ledger row.

### 7.4 IP is a soft signal

On each redemption and each hosted turn the bridge logs `ip_prefix` (IPv4 /24, IPv6 /48, same rule as agent fingerprints). If the prefix differs from the one stored at first redemption, it sets `ip_shift=true` on the row and MAY tell the page in `hosted.status` (`"ip_shift": true`). It MUST still serve the request when the secret matches. Operators can revoke the `jti` if the shift looks like sharing. The bridge does not do that by itself.

## 8. SQLite ledger

Used only when `BRIDGE_HOSTED_POOL=true`. BYO sessions are not written here. A restart still drops BYO sessions and in-memory page sockets. It MUST NOT drop the ledger.

Tables (names illustrative):

| Table | Rows |
|---|---|
| `invite` | `jti` primary key, `app`, `profile`, `exp`, `max_bindings`, `tokens_left`, `turns_left`, `minutes_left`, `secret_hash`, `bound_ip_prefix`, `ip_shift`, `created_at` |
| `revocation` | `jti` primary key, `revoked_at`, `reason` |
| `job` | `job_id`, `jti`, `sid`, `state`, `enqueued_at`, `started_at`, `finished_at` |

`minutes_left` is wall time while a job is `running`, not time sitting in queue. The bridge decrements it from its own clock so a worker cannot stop the clock by going silent. Silence longer than the remaining minutes fails the job.

**Agent tokens are not stored.** The bridge mints a token when a worker takes the job and sends it on the worker socket. On process restart the plaintext is gone. A worker that reconnects and still holds a job id receives a **rotated** token (the old one stops working, same as page `rotate`). The ledger still has the `jti`, the secret hash, and the remaining budget. Spent invites stay spent.

The SQLite file is the backup boundary:

- The compose file, in profile `hosted`, mounts a named volume and sets the usual `backup-volume.stop-during-backup=true` label so a snapshot is consistent.
- Losing the volume re-enables every invite the operator cannot remember to re-revoke. Treat the volume like other app data: back it up, and do not put it on a disposable disk.
- The public key is not secret. The private key is not in this volume. The worker secret is not in this volume; only its hash is in the environment.
- One replica remains mandatory. Two bridges MUST NOT share the file. SQLite here is a ledger for one process, not a cluster database.

`make destroy` on a hosted instance deletes that volume only when the operator asks for destroy, same as any other d.rymcg.tech app. `make uninstall` keeps it.

Revocation is `make revoke-invite jti=…`, which inserts into `revocation`. The bridge does not need the private key to revoke. A revoked `jti` fails even if the secret is correct. Revocation survives restarts.

## 9. Jobs, workers, and budgets

### 9.1 Page asks

The page sends `hosted.request` (section 11) on the existing page socket, after `hello` and `tools.set`. The bridge mints no token until a worker actually takes the job. It does create the ledger row at redemption time, and it enqueues a job.

If fewer than `BRIDGE_HOSTED_MAX_CONCURRENT` jobs are `running`, a waiting worker is assigned immediately. Otherwise the job stays `queued` and the page gets `queue_position` (1-based). Position updates are `hosted.status` when a job ahead finishes. Above `BRIDGE_HOSTED_MAX_QUEUE`, the response is `pool_full` and nothing is queued. A `pool_full` rejection does not consume a redemption; if this was the first attempt, the bridge rolls the ledger insert back so the visitor can retry. A wrong secret does not get this rollback.

### 9.2 Worker dials out

Workers open `wss://bridge.example.com/worker` (subprotocol `bridge.v1`) and send `worker.hello` with the bearer secret. The TCP peer does not need to be reachable from the bridge. Traefik routes `/worker` like `/page`: no request buffering. The origin allowlist does not apply; workers are not browsers. Auth is the bearer secret. Failed hellos are rate-limited like agent auth failures and then the socket is closed with 1008.

A ready worker sends `worker.ready`. The bridge sends `job.assign` with:

- `job_id`, `app`, `profile`
- `agent_url` and `agent_token` (the token the bridge just minted)
- remaining budget
- `sid` of the page session, for the worker's logs only

The worker runs an LLM loop. Its MCP client uses only that `agent_url`. It has no other MCP servers, no shell, and no network except the bridge and the model API. That sandbox is the pool app's job (read-only root, dropped capabilities, egress policy). The bridge assumes a worker that passed `worker.hello` is that sandbox. A stolen worker secret is operator-level compromise, same as a stolen bridge admin credential, and is rotated by changing `BRIDGE_WORKER_AUTH_HASH`.

Calls the worker makes with the minted token **skip the page approval prompt**. The visitor already asked for this run by redeeming the invite. BYO tokens on the same bridge still require Allow. The hosted token is a different value from any BYO token on that session. Page `rotate` MUST NOT be the only way to kill a hosted token; `hosted.cancel` and budget exhaustion revoke it. Page `revoke` ends the session and fails the job.

### 9.3 Budgets

The worker reports usage in `job.usage` (`tokens`, `turns`). The bridge subtracts from the ledger and replies `job.budget` with what is left. When any configured dimension hits zero, the bridge sends `job.stop` with reason `budget`, revokes the agent token, and tells the page `hosted.status` state `budget_exhausted`. The worker MUST stop calling the model after `job.stop`.

Wall-clock minutes are the bridge's own timer from `running` until `done`, `failed`, or `budget`. Queue time does not count.

Concurrency is the cap on `running`, not on queued. Queue position is what the page shows ("you are 3rd").

### 9.4 Chat relay

The visitor's text does not go through MCP tool calls. The page sends `chat.user`. The bridge forwards it to the worker that holds the job. The worker's model loop treats it as the next user turn. The worker sends `chat.agent` messages; the bridge forwards them to the page. `done: false` means a partial chunk; `done: true` ends the turn. The page appends chunks in order of `seq`.

Chat text is capped at `BRIDGE_MAX_FRAME_BYTES` per message, same as other page frames. The bridge does not persist transcripts. A restart loses the visible history even though the budget ledger remains. The page MAY keep its own copy in memory.

The worker does not receive the invite or the redemption secret.

## 10. Message schemas

Page → bridge, on `/page`, after `hello`. Unknown types follow SPEC.md: ignored unless they carry an `id`, in which case `error` / `unknown_type`.

```json
{ "type": "hosted.request",
  "invite": "<compact token>",
  "redemption_secret": "<omit on first use>" }

{ "type": "chat.user", "id": "u-1", "text": "Make the pad orange." }

{ "type": "hosted.cancel" }
```

Bridge → page:

```json
{ "type": "hosted.accepted",
  "job_id": "j-1",
  "state": "queued",
  "queue_position": 2,
  "redemption_secret": "<present only on first binding>",
  "budget": { "tokens": 50000, "turns": 40, "minutes": 30 } }

{ "type": "hosted.status",
  "job_id": "j-1",
  "state": "queued",
  "queue_position": 1,
  "ip_shift": false,
  "budget": { "tokens": 48000, "turns": 39, "minutes": 28 } }

{ "type": "hosted.error",
  "code": "bad_invite",
  "message": "invite signature rejected" }

{ "type": "chat.agent",
  "id": "a-1",
  "seq": 1,
  "text": "Setting the pad.",
  "done": false }
```

`hosted.error` codes: `hosted_disabled`, `bad_invite`, `expired`, `revoked`, `redeemed`, `app_mismatch`, `pool_full`, `budget_exhausted`, `no_worker`.

`hosted.status` states: `queued`, `running`, `done`, `failed`, `cancelled`, `budget_exhausted`.

Worker → bridge, on `/worker`:

```json
{ "type": "worker.hello", "worker_id": "pool-1", "secret": "<bearer>" }
{ "type": "worker.ready" }
{ "type": "job.usage", "job_id": "j-1", "tokens": 1200, "turns": 1 }
{ "type": "chat.agent", "job_id": "j-1", "id": "a-1", "seq": 1, "text": "…", "done": true }
{ "type": "job.done", "job_id": "j-1", "ok": true }
```

Bridge → worker:

```json
{ "type": "worker.welcome" }
{ "type": "job.assign",
  "job_id": "j-1",
  "app": "synth",
  "profile": "default",
  "sid": "<page sid>",
  "agent_url": "https://bridge.example.com/mcp/<token>",
  "agent_token": "<token>",
  "budget": { "tokens": 50000, "turns": 40, "minutes": 30 } }
{ "type": "job.budget", "job_id": "j-1", "budget": { "tokens": 48000, "turns": 39, "minutes": 28 } }
{ "type": "chat.user", "job_id": "j-1", "id": "u-1", "text": "Make the pad orange." }
{ "type": "job.stop", "job_id": "j-1", "reason": "budget" }
```

`agent_token` appears on the worker socket and nowhere in logs. Logs use `job_id`, `jti` (not the signature blob), `sid`, `app`, `profile`, `ip_prefix`, and budget numbers.

## 11. Sequence

```mermaid
sequenceDiagram
  participant Op as Operator
  participant Page as Page
  participant Br as mcp-bridge
  participant DB as SQLite
  participant W as mcp-agent-pool
  participant M as Model API

  Op->>Op: mint-invite offline Ed25519
  Note over Page: opens https://app.example.com/synth/#invite=…
  Page->>Br: hosted.request invite
  Br->>Br: verify signature, exp, app
  Br->>DB: insert jti, hash of new secret, budget
  Br->>Page: hosted.accepted secret, queue_position
  Page->>Page: localStorage secret, strip fragment
  W->>Br: worker.hello then worker.ready
  Br->>W: job.assign token, profile id, budget
  Page->>Br: chat.user
  Br->>W: chat.user
  W->>M: model call with operator system prompt
  W->>Br: MCP tools/call on /mcp/token
  Br->>Page: call
  Page->>Br: result
  Br->>W: tool result
  W->>Br: chat.agent and job.usage
  Br->>DB: subtract budget
  Br->>Page: chat.agent
  W->>Br: job.done
  Br->>Page: hosted.status done
```

A later visit in the same browser sends `hosted.request` with `invite` and `redemption_secret`. The bridge checks the hash, does not mint a second secret, and queues another job if the budget and `exp` still allow it.

## 12. Threat model

| Threat | What we do |
|---|---|
| Invite in a static-host log or `Referer` | Token lives in the URL fragment. The page strips the fragment after reading it. |
| Visitor pastes the whole URL into chat before redeeming | Whoever opens it first gets the binding. After that the secret is required. Operators who need a human in the loop before the first redeem should not publish the link in a public place. This race is accepted for v1. |
| Copied link after redeem | Rejected. The secret is not in the URL. |
| Replay of `hosted.request` | Same secret, same `jti`: resume, no extra binding. Wrong secret: `redeemed` once `max` bindings exist. |
| Spent invite after a bridge restart | The ledger remembers `jti` and the secret hash. Restart does not clear it. |
| Stolen worker secret | Attacker can take jobs and see tokens the bridge assigns. Rotate the worker secret. Workers are still limited to the MCP session they were given and to the model API. |
| Page tool descriptions or results inject instructions into the model | The operator's system prompt tells the model to treat tool text as data. The worker's only MCP server is this session, so a injected "call some other server" has nowhere to go. The bridge's existing result sanitizer (control characters, size cap) still applies. This does not stop the model from doing something harmful *with the page's own tools*. Profiles for consequential tools should leave those tools out, or the page's `consequentialHint` confirmation still runs because the call is a normal `tools/call`. |
| Budget exhaustion / loop | Token, turn, and wall-clock caps. Concurrency cap. Queue cap. `job.stop` revokes the agent token. |
| Forged invite | Ed25519 with a key the bridge does not hold. A bad signature does not touch the ledger. |
| Replay of an old invite after `exp` | `expired`, even with a valid signature and the right secret. |
| Operator regret | `revoke-invite` by `jti`. No private key required. |
| SQLite theft | Secret hashes and budget, not the invite private key and not agent tokens. Hashes are not enough to redeem. |
| IP-prefix flag as an access check | Forbidden. It is a log and a status bit so the operator can revoke. It is not a lock. |

## 13. Logging

Same redaction rules as SPEC.md section 14. Additional events: `hosted.redeemed`, `hosted.rejected` (code only), `hosted.queued`, `hosted.assigned`, `hosted.budget`, `hosted.done`, `invite.revoked`, `worker.connected`, `worker.rejected`. Log `jti`, never the compact token, never `redemption_secret`, never `agent_token`. IP fields are prefixes.

## 14. Open questions

1. Should the first redemption require a second click in the page ("Bind this browser") so a prefetch or a chat-app unfurler cannot win the race in section 12? Default in this design: no extra click. The fragment is not fetched by a normal unfurler, but a determined preview bot could run the JavaScript.
2. Persist chat transcripts in SQLite, or leave them ephemeral? This design leaves them ephemeral.
3. One hosted job at a time per page session, or a queue of turns inside one job? This design is one active job per session. A new `hosted.request` while `running` is rejected with `hosted.error` until the job finishes. Worth revisiting if people want to type ahead.
4. Does `max` greater than 1 mean "this many browsers" (what this design says) or "this many turns"? The claim name `max` is easy to misread. A later revision might rename it `max_bindings`.
5. Should the pool app be a second process in the same compose project instead of a separate d.rymcg.tech app? Separate is the assumption here so a model-runtime image does not have to share the bridge's scratch constraints.
6. Usage accounting when the provider's token count and the worker's count disagree. The bridge trusts `job.usage` from the worker. A malicious worker can under-report. The wall-clock cap is the backstop that does not trust the worker.
7. Whether hosted calls should still show the page's Allow dialog. The implementation skips it for the minted hosted token only, because the visitor asked for the run. `consequentialHint` on the page still applies inside the page, independent of the bridge approval prompt.

## 15. Implementation notes

- Wall-clock budget is stored as `seconds_left` (`minutes * 60`) and decremented once a second while a job is `running`. Status reports remaining minutes, rounded up. Queue time does not count.
- A wrong `redemption_secret` does not consume another binding. A missing secret does, until `max` bindings exist. After that the code is `redeemed`.
- A second `hosted.request` while a job is `queued` or `running` on that page session returns `hosted.error` code `busy`.
- `make keygen` writes the Ed25519 seed to `invite.key` (mode 0600) and prints the public key. `make hash-secret secret=...` prints the worker hash for `MCP_BRIDGE_WORKER_AUTH_HASH`.
- SQLite is `modernc.org/sqlite` so the bridge image stays `CGO_ENABLED=0` and scratch.
- The worker image is scratch plus a CA bundle so it can call an HTTPS model API. It dials the bridge and the model API only.
