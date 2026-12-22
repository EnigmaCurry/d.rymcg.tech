# Grimoire

[Grimoire](https://github.com/goniszewski/grimoire) is a local-first,
single-user bookmark manager. Save links, import browser bookmarks,
extract readable content, search by keyword or meaning, and optionally let
an AI provider summarize and organize your library. Everything is stored
in SQLite on your own server.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

This is Grimoire **1.x** (the complete rewrite). Its data layout is not
compatible with the old v0.5 image (`goniszewski/grimoire:legacy-v0.5`).

## Config

```
make config
```

This asks for the domain name and requires a sentry authentication
method (HTTP basic auth, OAuth2, or mTLS). The wizard does not offer
"no auth".

It also sets `GRIMOIRE_CORS_ORIGINS` to the browser-facing URL. Grimoire
rejects write requests (`POST`/`PUT`/`PATCH`/`DELETE`) whose `Origin`
header is not listed there, so the web UI silently cannot save anything
if it is wrong. If you change the domain later without running
`make config`, update `GRIMOIRE_CORS_ORIGINS` too; comma-separate extra
exact origins (for example a LAN hostname or an internal IP) if you reach
it by more than one URL.

### Authentication and Authorization

See [AUTH.md](../AUTH.md) for information on adding external
authentication on top of your app.

*IMPORTANT:* Grimoire 1.x has **no login of its own** - it is designed as
a loopback, single-user service, and upstream does not support exposing
it directly to the internet. The Traefik auth middleware is the only
access control, and it only decides who gets *in*: everybody who is
admitted has full access to the entire library. `make config` requires
HTTP basic auth, OAuth2 (optionally limited to an authorized group), or
mTLS. `make install` refuses to deploy while all three are still unset.
The only way to leave the URL open is to set `GRIMOIRE_ALLOW_NO_AUTH=true`
on purpose, in the env file or as a make variable
(`make install GRIMOIRE_ALLOW_NO_AUTH=true`).

The web UI, the bookmarklet, and the bookmarks API are reached through
that authenticated URL. The daemon serves the frontend and the API from
one origin.

HTTP basic auth removes the `Authorization` header before the request
is forwarded. Grimoire rejects any `Authorization` header that is not a
Bearer integration token, so the basic-auth credential must not be
passed through. A headless client that needs
`Authorization: Bearer ...` uses the `/mcp` router below.

### Headless MCP (`/mcp`)

Grimoire's MCP endpoint is `https://<domain>/mcp`. It authenticates
with an opaque Bearer integration token (`limp_it_...`), created under
**Settings → Browser Integration** or with `POST /integration-tokens`.
`--skip-jwt-bearer-tokens` only skips OIDC-signed JWTs, so it does not
admit these tokens.

With `GRIMOIRE_OAUTH2=true`, the main router still requires an
oauth2-proxy session. A Bearer-only client (no session cookie) is
rejected there: a browser document navigation is redirected to login
(`302`), and an API or MCP client gets forward-auth's `401`. The
client `Authorization` header is left in place unless
`OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` or
`OAUTH2_PROXY_SET_BASIC_AUTH` is enabled. Either way, oauth2-proxy
rejects the request before Grimoire sees the token. HTTP basic auth
removes `Authorization`, so the same client fails there for a
different reason.

`GRIMOIRE_MCP_BYPASS_AUTH` defaults to `false`. Set it to `true` to add
a higher-priority Traefik router that matches `/mcp` and `/mcp/...`
only:

- TLS stays on, via the same `GRIMOIRE_TRAEFIK_ENTRYPOINT` as the app.
- `GRIMOIRE_IP_SOURCERANGE` still applies.
- The router's middleware list is only `GRIMOIRE_IP_SOURCERANGE`.
  oauth2-proxy, the `401` to login redirect, and HTTP basic auth stay
  on the main router. `GRIMOIRE_MTLS_AUTHORIZED_CERTS` (the cert-name
  check) is not applied on `/mcp`.
- When `GRIMOIRE_MTLS_AUTH=true`, this router sets
  `tls.options=step_ca_mTLS@file`. Traefik enforces that at the TLS
  handshake, before the path is known, so a client certificate signed
  by Step-CA is required. The cert-name check is skipped, so any
  Step-CA-signed client certificate passes, subject to the IP allowlist
  and Grimoire's own Bearer token.
- Grimoire still requires a valid Bearer integration token. A request
  without one gets `401` from Grimoire.

The web UI, the bookmarks API, and `POST /integration-tokens` stay on
the main router, behind the sentry auth you configured.

```
make reconfigure var=GRIMOIRE_MCP_BYPASS_AUTH=true
make install
```

`make config` asks when you run it in a terminal. The default answer
is no. A non-interactive `make config` leaves an existing value as it
is, and writes `false` only when the line is missing.

If `reconfigure` reports that `GRIMOIRE_MCP_BYPASS_AUTH` is not in the
env file, that file was created before this setting existed. Run
`make config`, or append `GRIMOIRE_MCP_BYPASS_AUTH=false` and run
`reconfigure` again. `make install` appends the `false` default when
the line is missing, which keeps `/mcp` on the main router.

Leave the setting `false` when every client can pass sentry auth.
When it is `true`, the IP allowlist is the network control in front of
the token check. When mTLS is also on, the handshake still requires a
Step-CA client certificate, and `GRIMOIRE_MTLS_AUTHORIZED_CERTS` does
not limit which of those certificates may call `/mcp`. Prefer a LAN or
VPN `GRIMOIRE_IP_SOURCERANGE` when the host is reachable from the
internet. `make install` prints a warning when the bypass is on and the
allowlist contains `0.0.0.0/0` or `::/0`.

Point the MCP client at `https://<domain>/mcp` with
`Authorization: Bearer <integration token>` and no other credential.

OAuth2 forwards that bearer token. The shared `forward-auth` middleware
copies identity headers from oauth2-proxy and leaves the client
`Authorization` header in place, unless oauth2-proxy is configured to
set `Authorization` itself (`OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` or
`OAUTH2_PROXY_SET_BASIC_AUTH`). The client still presents the
oauth2-proxy session; the bearer token is Grimoire's integration token.

## Install

```
make install
make open
```

Run `make install` to deploy, then open the URL. Grimoire starts with an
empty library; import your browser bookmarks from the app's import dialog.

## AI and semantic search

AI is optional: without a provider Grimoire still saves, extracts and
keyword-searches bookmarks. To enable summaries, automatic tags, semantic
embeddings or hybrid search, open **Settings → AI** and point it at any
OpenAI-compatible chat/embeddings endpoint. That includes:

- a local [Ollama](../ollama#readme) server (`http://<your-ollama>:11434`
  with an OpenAI-compatible path, plus an embedding model such as
  `nomic-embed-text`), or
- any hosted OpenAI-compatible API (a key, and a base URL if it is not
  OpenAI itself).

The `LLM_*` and `EMBEDDING_*` variables mentioned in upstream's Docker
docs can seed defaults on first start, but they are left commented out in
`.env-dist`: values saved in the app's Settings always win, and those
settings live in the volume.

## Local integrations

- REST API reference: <https://github.com/goniszewski/grimoire/blob/main/API.md>
- MCP: `https://<domain>/mcp` with a Bearer integration token created
  under **Settings → Browser Integration** (or `POST /integration-tokens`).
  Set `GRIMOIRE_MCP_BYPASS_AUTH=true` so a headless client is not sent
  through oauth2-proxy or HTTP basic auth. See
  [Headless MCP](#headless-mcp-mcp). Do not combine that token with HTTP
  basic auth: Traefik removes `Authorization` in that mode. With OAuth2
  and the bypass left off, forward-auth forwards the bearer token along
  with the session cookie.

## Backup

Everything is in one volume, `grimoire-data` (mounted at `/data`): the
SQLite database, runtime settings, and Grimoire's own backup snapshots.
The service is labelled `backup-volume.stop-during-backup=true`, so the
[backup-volume](../backup-volume#readme) app can snapshot it safely.

Grimoire can also make and verify portable snapshots itself; see the app's
**Settings** or run the `grimoire` CLI inside the container:

```
docker compose cp grimoire:/data/backups ./grimoire-backups   # copy snapshots out
make shell                                                    # then: bun src/cli.ts backup list
```

## Destroy

```
make destroy
```

This completely removes the container and the `grimoire-data` volume.
