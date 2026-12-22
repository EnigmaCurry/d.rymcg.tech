# oauth2-proxy

[oauth2-proxy](https://github.com/oauth2-proxy/oauth2-proxy) is a reverse proxy
and OpenID Connect (OIDC) Relying Party that provides authentication for
downstream applications via Traefik's `forwardAuth` middleware. It is the
d.rymcg.tech replacement for the older, unmaintained
[traefik-forward-auth](https://github.com/thomseddon/traefik-forward-auth).

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

By default, it delegates authentication to a self-hosted
[Authentik](../authentik) instance via OIDC discovery. The config wizard
also offers `forgejo` (the provider this project used before Authentik)
and `other-oidc` for any other issuer. An existing env with
`OAUTH2_PROXY_SELECTED_PROVIDER=forgejo` still configures and runs.

## What this container does

- Sits behind Traefik on a dedicated auth subdomain (default
  `auth.${ROOT_DOMAIN}`).
- Registers a Traefik middleware named `forward-auth@docker` that guards
  any app router it's applied to. That name is a chain: Traefik first
  calls `/oauth2/auth`, then strips the oauth2-proxy session cookie
  (`_oauth2_proxy` and `_oauth2_proxy_*`) before the request reaches
  the app. Other cookies stay on the request. The public auth host
  (`OAUTH2_PROXY_HOST`, `/oauth2/*`) is not on that chain, so login
  and callback still receive the cookie.
- On an unauthenticated browser navigation, redirects the user to the
  upstream OIDC provider to log in. Other clients receive `401`.
- On success, sets a session cookie scoped to `.${ROOT_DOMAIN}` so a single
  login covers every app on this server.
- Emits `X-Auth-Request-Email`, `X-Auth-Request-User`,
  `X-Auth-Request-Preferred-Username`, and `X-Auth-Request-Groups` headers
  into the request going to the downstream app, so apps can identify the
  logged-in user from a trusted header. When an app sets
  `<APPNAME>_OAUTH2_AUTHORIZED_GROUP`, it also attaches a group-membership
  check that reads `X-Auth-Request-Groups` and rejects the request if the
  user isn't a member of that group. A blank group skips that check:
  `forward-auth` still requires a login, and any authenticated user is
  allowed.

## Image

`make install` pulls the official multi-arch image
`quay.io/oauth2-proxy/oauth2-proxy` and adds a thin CA-certificate
layer for Step-CA and `OAUTH2_PROXY_EXTRA_CA_CERT_URLS`. Pin the image
with `OAUTH2_PROXY_IMAGE` (default
`quay.io/oauth2-proxy/oauth2-proxy:v7.15.6`). An existing env file that
only sets `OAUTH2_PROXY_VERSION` still selects that official tag.
`OAUTH2_PROXY_REPO` in an older env file is unused.

## Configuration

Install [Authentik](../authentik) in this Docker context first
(`make authentik config` and `make authentik install`). That creates the
`oauth2-proxy` OAuth2 client and writes its id and secret into
`authentik/.env_<context>_default`.

Now in this directory (`oauth2-proxy`), run:

```
make config
```

Answer the questions. Defaults are correct in most cases.

The wizard will:
1. Prompt for the auth domain (default `auth.${ROOT_DOMAIN}`) and cookie
   domain (default `${ROOT_DOMAIN}`).
2. Generate a random cookie encryption secret.
3. Ask for the OIDC provider. **authentik** (the default) copies the
   issuer, client id, and client secret from the Authentik config.
   **forgejo** asks for the Forgejo host and a confidential OAuth2
   client created at `https://<forgejo>/user/settings/applications`,
   with redirect URI `https://<auth host>/oauth2/callback`.
   **other-oidc** asks you to paste an issuer URL and client.
4. For Authentik, set the scope to `openid email profile` and the groups
   claim to `groups`. For Forgejo, set the scope to
   `openid email profile groups` and the same claim name.

The issuer URL must match Authentik's discovery document, including the
trailing slash:

```
https://id.example.com/application/o/oauth2-proxy/
```

Then install:

```
make install
```

Check logs for errors:

```
make logs
```

## How the middleware is used by apps

Apps enable sentry auth by setting `<APPNAME>_OAUTH2=true` in their
`.env`, then reinstalling. `<APPNAME>_OAUTH2_AUTHORIZED_GROUP` is
optional. Leave it blank to allow every authenticated user. Set it to
require membership in one OIDC group.

The group name is matched against `X-Auth-Request-Groups`. Both
Authentik and Forgejo put that list in a claim named `groups`
(`OAUTH2_PROXY_OIDC_GROUPS_CLAIM=groups`). The strings inside the claim
are not the same:

- **Authentik:** the group name, exactly as it is written in Authentik.
  A group called `e2e:allowed` is the string `e2e:allowed`.
- **Forgejo:** organization names, plus `org:team` for each team the
  user belongs to. The team half is the team's lower-case name, so
  organization `e2e` and team `Allowed` is `e2e` and `e2e:allowed`.
  Those values are present when the token's scope includes `groups`.
  Membership that the user has not made public is left out unless the
  scope also includes `read:organization`.

`<APP>_OAUTH2_AUTHORIZED_GROUP` has to be one of those strings. An
Authentik group and a Forgejo team only line up when you chose the same
spelling, for example Authentik group `e2e:allowed` and Forgejo team
`allowed` in organization `e2e`. Membership is managed entirely at the
provider. Adding or removing users doesn't require a Traefik change. A
provider that does not emit the claim needs the group left blank, or
every login ends in `403`. An env upgraded from before
`OAUTH2_PROXY_OIDC_GROUPS_CLAIM` existed leaves the claim empty, which
is the old Forgejo behavior: login works, and a set group matches nothing.

Each app's ytt template renders the same routers:

- The main router carries `forward-auth@docker` (the identity check,
  then cookie stripping) and, only when a group is set, `<app>-oauth2`
  (the `headauth` check on `X-Auth-Request-Groups`). An unauthenticated API, MCP, or XHR client
  gets forward-auth's `401`, including any `WWW-Authenticate` header.
  A `401` from the app itself is returned unchanged.
- A higher-priority **browser** router matches document navigations
  (`Sec-Fetch-Mode: navigate`, `Sec-Fetch-Dest: document`, or
  `Accept: text/html` when `Sec-Fetch-Mode` is absent). It adds the
  per-app `oauth2-errors` middleware, which rewrites that `401` to a
  `302` at `/oauth2/start?rd={url}`. `{url}` is Traefik's escaped
  request URL (scheme, host, path, and query), so login returns to the
  original deep link instead of the site root. This needs Traefik
  `v3.5.2` or newer; this repo's image is `traefik:v3.7`. On `v3.7.13`
  and later the scheme also follows `X-Forwarded-Proto`.
- A higher-priority **OPTIONS** router matches the same host rule with
  `Method(OPTIONS)` and does not attach forward-auth or headauth. Browser
  CORS preflights are sent with no session cookie; the app answers them
  itself. `skip-auth-preflight` on oauth2-proxy does not help here:
  Traefik's forwardAuth subrequest defaults to `GET`, so oauth2-proxy
  never sees `OPTIONS`.

Traefik's `errors` middleware cannot tell a forward-auth `401` from a
`401` produced by the app. That is why the redirect lives only on the
browser router. A logged-in browser whose document request is answered
`401` by the app is still sent through login, and a still-valid session
can bounce back and loop. API routes are unaffected because those
clients do not match the browser rule.

Router priority is `701 + len(router_rule)` for OPTIONS and
`700 + len(router_rule)` for the browser router. The floor of 700 is
above the longest expanded main rule in this repo: MinIO's
`Host || HostRegexp` rule is 547 characters when both names are the
253-character DNS maximum. `len(router_rule)` is only a tie-break so a
longer sibling rule (a path prefix on the same host) ranks above a
shorter one. It is not compared with the hostname Traefik sees, because
at render time that name is still a `${...}` placeholder.
Explicit bypasses stay above this band: the error-pages catch-all is
priority 10, registry's public routers are 100, and Grimoire's `/mcp`
bypass is 1000. The highest value this formula produces here is under
850.

The `X-Auth-Request-Email` header sent to the app contains the logged-in
user's email address (as reported by the IdP). Apps that trust this
header can use it to identify the user and enforce their own fine-grained
permissions. (Note: this is a change from the older `traefik-forward-auth`
setup, which emitted `X-Forwarded-User` — downstream apps configured to
trust that header need to be pointed at `X-Auth-Request-Email` instead.)

## Client Authorization headers

`forward-auth` copies these response headers from `/oauth2/auth` onto the
request that reaches the app:

`X-Auth-Request-User`, `X-Auth-Request-Email`,
`X-Auth-Request-Preferred-Username`, `X-Auth-Request-Groups`,
`X-Forwarded-User`, `X-Forwarded-Email`,
`X-Forwarded-Preferred-Username`, `X-Forwarded-Groups`, `Remote-User`,
`Remote-Email`, `Remote-Groups`.

Traefik replaces each listed header with the value oauth2-proxy returned,
and clears it when oauth2-proxy sent nothing. That is what stops a client
from spoofing the identity headers.

`Authorization` is left off that list unless you opt in. oauth2-proxy does
not send `Authorization` on `/oauth2/auth` while
`OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` and `OAUTH2_PROXY_SET_BASIC_AUTH`
are false, so listing the name would delete a client
`Authorization: Bearer ...` token before the app could see it. API keys
and app integration tokens (for example Grimoire MCP) need that header to
arrive intact. The session cookie is still what authenticates the user to
the proxy.

To have oauth2-proxy set `Authorization`, and have Traefik install that
value in place of the client's, set one flag and reinstall (`make install`
regenerates the middleware label; `make restart` does not):

- `OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=true` sends
  `Authorization: Bearer <id_token>`.
- `OAUTH2_PROXY_SET_BASIC_AUTH=true` sends `Authorization: Basic ...` for
  the logged-in user. Set `OAUTH2_PROXY_BASIC_AUTH_PASSWORD` to the
  password placed in that header.

Enable at most one of them. Leave both false for the apps in this
repository: they identify the user from `X-Auth-Request-Email` and
`X-Auth-Request-Groups`.

`OAUTH2_PROXY_PASS_AUTHORIZATION_HEADER` applies when oauth2-proxy proxies
to its own upstream. This deployment answers `/oauth2/auth` with
`static://202`, so that flag does not change the headers Traefik copies.
Use `OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` when the app should receive
the ID token in `Authorization`.

## Session cookie stripping

The shared session cookie is scoped to `.${OAUTH2_PROXY_COOKIE_DOMAIN}`,
so the browser sends it to every app on this server. In forward-auth
mode oauth2-proxy never proxies the app request, so Traefik would
otherwise forward that cookie to the backend. A compromised or
request-echoing app could then replay the session against other
protected apps.

`forward-auth@docker` is a chain. After `/oauth2/auth` accepts the
request, Traefik runs `strip-oauth2-cookie@file`, which removes
`TRAEFIK_STRIP_OAUTH2_COOKIE_NAME` (default `_oauth2_proxy`) and every
cookie whose name starts with that value plus `_`, including split
cookies (`_oauth2_proxy_0`) and `_oauth2_proxy_csrf`. App cookies stay
on the request. Traefik still adds the `X-Auth-Request-*` identity
headers.

Apps keep attaching `forward-auth@docker`. The Traefik image must
include the `stripoauth2cookie` local plugin, which
`make traefik install` builds in. Cookie stripping on OAuth2 apps
requires Traefik plugins: leave `TRAEFIK_PLUGINS=true` (the default).
`make oauth2-proxy install` checks a Traefik container on this Docker
context and refuses to continue when that container is missing the
plugin, the `@file` middleware, or a matching cookie name.

The cookie is scoped to `.${OAUTH2_PROXY_COOKIE_DOMAIN}`, so the
browser still sends it to every host on that domain. Traefik always
defines `strip-oauth2-cookie@file`. When plugins are on, that
middleware is the plugin. When `TRAEFIK_PLUGINS=false`, it is a no-op
headers middleware, so app routers can still attach the same name.
HTTP apps require Traefik's file provider
(`TRAEFIK_FILE_PROVIDER=true`, the default). With the file provider
off, `strip-oauth2-cookie@file` does not load and those routers fail.
Every HTTP app router managed by d.rymcg.tech attaches
`strip-oauth2-cookie@file`, including unprotected apps, HTTP
basic-auth apps, mTLS-only apps, OAuth2 `-options` routers, and
bypass routers such as Grimoire `/mcp`. Those apps need `make install`
after Traefik is updated so the rendered router picks up the
middleware. oauth2-proxy's own public router (`OAUTH2_PROXY_HOST`,
`/oauth2/*`) does not attach it, so login and callback still receive
the cookie. An entrypoint-wide strip cannot do this: `forward-auth`
itself needs the cookie on the auth subrequest.

`OAUTH2_PROXY_COOKIE_NAME` and `TRAEFIK_STRIP_OAUTH2_COOKIE_NAME`
must be the same value. Traefik cannot read oauth2-proxy's env file.
If you change the cookie name, set both variables and reinstall
Traefik and oauth2-proxy. `make oauth2-proxy install` reads
`cookieName` from the running Traefik file-provider config and
refuses a mismatch, including when the env files on disk were
changed without reinstalling Traefik.

Stripping cannot cover every host that receives the cookie. TCP and
TLS-passthrough routers never expose HTTP headers to Traefik, so
nothing can be stripped there. Hosts under the cookie domain that
this Traefik does not serve, such as another server or another
d.rymcg.tech setup on the same root domain, also still receive the
cookie. Narrowing `OAUTH2_PROXY_COOKIE_DOMAIN` is the complete fix
for those cases. `TRAEFIK_PLUGINS=false` leaves the `@file`
middleware in place as a no-op, so those servers also keep receiving
the cookie.

## Upgrade

Existing installs keep working with `OAUTH2_PROXY_VERSION` and without
`OAUTH2_PROXY_IMAGE`. Run `make install` so the container is rebuilt
from the official prebuilt image instead of compiling Go on the host.

Cookie stripping needs Traefik updated first. oauth2-proxy requires
Traefik plugins (`TRAEFIK_PLUGINS=true`, the default). Every app
router also needs Traefik's `strip-oauth2-cookie@file` middleware,
which `make traefik install` writes. `make restart` does not rebuild
the Traefik image or rewrite labels.

1. In `traefik`, run `make install`. That rebuilds the image with the
   vendored `stripoauth2cookie` plugin, writes
   `strip-oauth2-cookie@file`, and reloads Traefik. Until this
   finishes, leave oauth2-proxy on the previous labels: a chain that
   names a missing `@file` middleware makes every protected app fail.
   An app reinstalled before this step would also name that missing
   middleware; `make install` on the app refuses that when Traefik is
   already running.
2. In this directory, run `make install`. That rewrites `forward-auth`
   into the chain that uses `strip-oauth2-cookie@file` and regenerates
   `authResponseHeaders` on `forward-auth-check`.
3. Reinstall every app so its HTTP routers attach
   `strip-oauth2-cookie@file`. OAuth2 apps keep using
   `forward-auth@docker`; the extra `@file` attachment covers their
   `-options` routers and any bypass router that skips forward-auth.

If oauth2-proxy is reinstalled first, protected apps stay down until
Traefik is rebuilt and oauth2-proxy is installed again. Updating
Traefik first leaves the old `forward-auth` middleware in place, so
login keeps working and cookies still reach backends until step 2.
Apps keep receiving the cookie until they are reinstalled.

Two earlier changes still need a reinstall before they take effect.
`make restart` does not rewrite Traefik labels.

- In this directory, run `make install`. That regenerates the
  `forward-auth-check` middleware's `authResponseHeaders` label. With
  `OAUTH2_PROXY_SET_AUTHORIZATION_HEADER` and
  `OAUTH2_PROXY_SET_BASIC_AUTH` left false, Traefik keeps the client
  `Authorization` header. An install that still has the previous label,
  which listed `Authorization`, clears that header before the app sees
  it.
- A blank `<APPNAME>_OAUTH2_AUTHORIZED_GROUP` allows any authenticated
  IdP user. The previous app templates attached `headauth` with an empty
  allow list, which denied everyone. Run `make install` in each app that
  leaves the group blank so the rendered router drops that check.

## Logging out

`make logout-url` prints the browser URL for the selected provider.

With **authentik**, that URL ends both sessions. It clears the
oauth2-proxy cookie, then sends the browser to Authentik's end-session
endpoint:

```
https://<auth host>/oauth2/sign_out?rd=https%3A%2F%2F<id host>%2Fapplication%2Fo%2Foauth2-proxy%2Fend-session%2F
```

That provider's invalidation flow is `default-invalidation-flow`, the
flow with the User Logout stage. `default-provider-invalidation-flow`
does not log the user out of Authentik, so the next visit would sign
them straight back in. Authentik's Forgejo OAuth provider uses the
same flow, so signing out of Forgejo ends the Authentik session as well.

`rd` is allowed because `OAUTH2_PROXY_WHITELIST_DOMAINS` includes the
cookie domain. After that URL, the next visit to an app asks Authentik
to log in again. An Authentik that was installed before this change
picks it up on `make authentik install`, or on
`make authentik ensure-invalidation-flow` if the stack is already up.
`make oauth2-proxy config` applies it too when Authentik is running.
It does not call Authentik when the selected provider is `forgejo` or
`other-oidc`.

With **forgejo**, the URL is only
`https://<auth host>/oauth2/sign_out`. Forgejo has no end-session
endpoint, so this clears the oauth2-proxy cookie and leaves the Forgejo
session in place. The next visit can sign the user straight back in
until they log out of Forgejo as well. `other-oidc` prints the same
cookie-only URL.

`OAUTH2_PROXY_BACKEND_LOGOUT_URL` is passed through to oauth2-proxy's
`--backend-logout-url` (v7.15). Leave it empty. When it is set,
`/oauth2/sign_out` redirects there instead of honoring `rd`. The value
may contain `{id_token}` if a provider requires an id_token_hint.

Session cookies still expire after `OAUTH2_PROXY_COOKIE_EXPIRE`
(default `12h`) if the user never visits the logout URL.

## Step-CA

If you are using a self-hosted certificate authority like
[step-ca](../step-ca), configure the oauth2-proxy container to trust your
root CA certificate.

`make config` does this for you: it copies `ENABLED`, `ENDPOINT` and
`FINGERPRINT` from the Traefik config (`TRAEFIK_STEP_CA_*`) of the same
Docker context. If Traefik doesn't use Step-CA, the trust is turned off.
`ZERO_CERTS` is not copied: oauth2-proxy usually still needs the public
CAs to reach your OIDC provider. Run `make install` afterwards to rebuild
the image with the new trust store.

The settings, in your `.env_{CONTEXT}` file:

```
OAUTH2_PROXY_STEP_CA_ENABLED=true
OAUTH2_PROXY_STEP_CA_ENDPOINT=https://ca.example.com
OAUTH2_PROXY_STEP_CA_FINGERPRINT=xxxxxxxxxxxxxxxxxxxxxxxx
## Delete all other CAs that came from the alpine ca-certificates:
OAUTH2_PROXY_STEP_CA_ZERO_CERTS=false
```

 * `OAUTH2_PROXY_STEP_CA_ENABLED` must be `true` to turn on this feature.
 * `OAUTH2_PROXY_STEP_CA_ENDPOINT` must be the main URL for your
   [step-ca](../step-ca) instance.
 * `OAUTH2_PROXY_STEP_CA_FINGERPRINT` must be the public fingerprint of
   your Step-CA instance (eg `make inspect-fingerprint`).

You can inspect the trusted CAs list (the official image is distroless
and has no shell, so copy the file out first):

```
docker cp oauth2-proxy:/etc/ssl/certs/ca-certificates.crt .
less ca-certificates.crt
```
