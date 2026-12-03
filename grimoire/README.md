# Grimoire

[Grimoire](https://github.com/goniszewski/grimoire) is a local-first,
single-user bookmark manager. Save links, import browser bookmarks,
extract readable content, search by keyword or meaning, and optionally let
an AI provider summarize and organize your library. Everything is stored
in SQLite on your own server.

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

Anything that talks to the daemon (the web UI, the bookmarklet, the REST
API, MCP) is reached through the same authenticated URL, because the
daemon serves the frontend and the API from one origin.

When HTTP Basic Auth is enabled, Traefik strips the `Authorization`
header before forwarding the request. Grimoire rejects a non-Bearer
`Authorization` header (`Authorization must use a bearer integration
token`), so the Basic credential must not be passed through. A client
that also needs `Authorization: Bearer ...` (an integration token, such
as MCP) cannot send that header alongside HTTP Basic Auth. Use OAuth2
or mTLS for those clients.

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
- MCP: `https://<domain>/mcp`, with a bearer token created under
  **Settings → Browser Integration** (or `POST /integration-tokens`).
  Behind the proxy, the client must also pass the proxy's auth. Do not
  combine that bearer token with HTTP Basic Auth: Traefik removes the
  `Authorization` header in that mode, so use OAuth2 or mTLS instead.
  With OAuth2, forward-auth forwards the bearer token along with the
  session cookie.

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
