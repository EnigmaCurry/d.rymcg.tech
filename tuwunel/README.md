# Tuwunel

[Tuwunel](https://github.com/matrix-construct/tuwunel) is a Matrix
homeserver written in Rust with embedded RocksDB. It is the official
successor to Conduwuit (and Conduit). This project runs the official
image `ghcr.io/matrix-construct/tuwunel`, pinned in `.env-dist`.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech)
project. If you are new to d.rymcg.tech, read the
[main README.md](../README.md) first.

The default install is a **private** homeserver:

* Federation with other Matrix servers is off
  (`TUWUNEL_ALLOW_FEDERATION=false`). Newly created rooms, including
  `#admins:<server_name>`, are marked non-federated on first boot.
* Registration is closed from the first boot. No registration token
  is generated or mounted, and
  `GET /_matrix/client/v3/register/available` returns 403. Open
  registration without a token stays off. After install, create the
  first admin with `make create-admin user=<name>`. Add more users
  from the admin room with `!admin users create-user <name>`, or
  with `make create-user user=<name>`. Token-gated signup is
  optional: `make enable-registration` then
  `make disable-registration`.
* Unauthenticated profile lookups are refused
  (`profile.require_auth=true`).
* Upstream OIDC / SSO is off (`TUWUNEL_OIDC_ENABLE=false`). No
  identity-provider variables are passed into the container.
* Traefik terminates HTTPS on `TUWUNEL_TRAEFIK_HOST`. There is no
  Traefik OAuth2 or HTTP basic-auth middleware on this host. Matrix
  clients and federation authenticate with Matrix itself on
  `/_matrix/*` and `/.well-known/matrix/*`. A Traefik login wall on
  those paths would break Element, Cinny, and other clients.

Tuwunel serves its own `/.well-known/matrix/client` response. When
federation is on it also serves `/.well-known/matrix/server` pointing
at `<TUWUNEL_TRAEFIK_HOST>:<PUBLIC_HTTPS_PORT>` (usually `:443`), so
port 8448 does not need to be published.

## Traefik encoded characters

This repository's Traefik defaults reject encoded `#` and `/` in URL
paths (`TRAEFIK_ALLOW_ENCODED_HASH=false`,
`TRAEFIK_ALLOW_ENCODED_SLASH=false`). Matrix clients send room aliases
as `%23`, for example
`GET /_matrix/client/v3/directory/room/%23admins%3Aexample.com`, and
some event IDs contain `%2F`. Traefik then returns HTTP 400 before
Tuwunel sees the request. Repeated 400s can also trip the default
Traefik fail2ban rule.

Those flags live on the Traefik entrypoints and apply to every app on
the server. This project does not change them. Before using room
aliases, set both flags on the `traefik` project and reinstall
Traefik:

```
make -C ../traefik reconfigure var=TRAEFIK_ALLOW_ENCODED_HASH=true
make -C ../traefik reconfigure var=TRAEFIK_ALLOW_ENCODED_SLASH=true
make -C ../traefik install
```

Leave the other `TRAEFIK_ALLOW_ENCODED_*` flags at their defaults
unless a client actually sends those characters.

## Config

```
make config
```

Your answers are saved in `.env_{DOCKER_CONTEXT}_{INSTANCE}`.

`make config` asks for:

* The homeserver domain (`TUWUNEL_TRAEFIK_HOST`).
* The Matrix `server_name` (`TUWUNEL_SERVER_NAME`). The default is the
  Traefik host, so user IDs look like `@alice:tuwunel.example.com`.
* Whether to enable federation. The default is no.
* When `server_name` differs from the Traefik host, whether to also
  serve `/.well-known/matrix` on `TUWUNEL_SERVER_NAME`. The default
  is yes.

A fresh config leaves registration closed
(`TUWUNEL_REGISTRATION_ENABLE=false`). No token is generated unless
you later run `make enable-registration`. Re-running `make config`
keeps the current `TUWUNEL_REGISTRATION_ENABLE` value. It does not
reopen registration after `make disable-registration`.

### `server_name` is permanent

Tuwunel records `server_name` in the database on first boot. A later
start with a different name is refused. Changing it means
`make destroy` (this deletes the volume) and starting over. Choose
the name before the first `make install`.

The admin room's federation flag is also written on first boot and
cannot be changed later. This project creates that room with
federation off.

### Private by default, and how to enable federation

Leave `TUWUNEL_ALLOW_FEDERATION=false` for a private server. Local
users can still chat with each other. Other homeservers cannot join
rooms or exchange events, and `/.well-known/matrix/server` returns
404. Rooms created in this mode keep `m.federate: false`.

To federate:

```
make reconfigure var=TUWUNEL_ALLOW_FEDERATION=true
make install
```

Or run `make enable-federation`. After that, Tuwunel publishes
`well_known.server` as `<host>:<PUBLIC_HTTPS_PORT>`. Other servers
reach federation on the same HTTPS port Traefik already uses.
Rooms created after federation is enabled can federate. Rooms created
while the server was private stay local-only.

Matrix federation discovery fetches
`https://<server_name>/.well-known/matrix/server` on TCP port 443.
If `PUBLIC_HTTPS_PORT` is not 443, other homeservers cannot complete
that lookup unless something also serves the well-known file on port
443. Client apps can still be pointed at a non-443 homeserver URL by
hand.

Confirm federation with:

```
curl -sS "https://tuwunel.example.com/.well-known/matrix/server"
curl -sS "https://tuwunel.example.com/_matrix/federation/v1/version"
```

Turn federation off again with `make disable-federation`. Tuwunel
documents that disabling federation after a server has already
federated can leave rooms in a broken state. Prefer leaving it off
from the start if you want a private server.

### `@user:example.com` delegation

If you want IDs like `@alice:example.com` while Tuwunel is hosted at
`tuwunel.d.example.com`:

1. Set `TUWUNEL_SERVER_NAME=example.com` **before first boot**.
2. Leave `TUWUNEL_DELEGATE_ROOT_DOMAIN=true` (the default whenever
   `TUWUNEL_SERVER_NAME` differs from `TUWUNEL_TRAEFIK_HOST`).
3. Make sure `example.com` already has DNS and a Traefik certificate
   on this server. `ROOT_DOMAIN` may be `d.example.com`; discovery
   still has to answer on `example.com`, because that is the
   `server_name`.
4. Run `make install`.

Traefik then routes
`Host(tuwunel.d.example.com) || (Host(example.com) && (Path(/.well-known/matrix) || PathPrefix(/.well-known/matrix/)))`
to Tuwunel. Clients that start from `example.com` discover
`https://tuwunel.d.example.com`. See Tuwunel's
[root domain delegation](https://matrix-construct.github.io/tuwunel/deploying/root-domain-delegation.html)
guide.

When `TUWUNEL_SERVER_NAME` equals `TUWUNEL_TRAEFIK_HOST` (or is
blank), `make config` and `make install` set
`TUWUNEL_DELEGATE_ROOT_DOMAIN=false` and leave
`TUWUNEL_DELEGATE_HOST` empty.

If something else already serves `/.well-known/matrix` on
`example.com`, set `TUWUNEL_DELEGATE_ROOT_DOMAIN=false` and publish
the two well-known JSON documents on that site instead.

### Optional root path redirect

By default (`TUWUNEL_ROOT_REDIRECT_URL=` blank), visiting
`https://<TUWUNEL_TRAEFIK_HOST>/` reaches Tuwunel directly and shows
its plain-text greeting.

If you prefer `/` to send browsers to a Matrix web client (such as
Element Web), set `TUWUNEL_ROOT_REDIRECT_URL` to an `http://` or
`https://` URL and reinstall:

```
make reconfigure var=TUWUNEL_ROOT_REDIRECT_URL=https://app.element.io
make install
```

On an instance env file created before this option existed,
`make reconfigure` fails with `TUWUNEL_ROOT_REDIRECT_URL not found`
until `make derive-config` (or `make install`) has added the blank
key. Run `make derive-config` first on an existing install:

```
make derive-config
make reconfigure var=TUWUNEL_ROOT_REDIRECT_URL=https://app.element.io
make install
```

Traefik adds a temporary redirect (HTTP 302/307, not permanently
cached by browsers) for the exact path `/` on `TUWUNEL_TRAEFIK_HOST`
only. Requests to `/` with a query string (such as `/?x=1`) are
redirected as well because Traefik's `Path` matcher ignores query
strings. Every other path (`/_matrix/*`, `/.well-known/*`,
`/_tuwunel/*`) and any delegated `TUWUNEL_SERVER_NAME` host remain
untouched.

Allowed values: `http://` or `https://`, a hostname of letters,
digits, dots, and hyphens (with optional `:port`), and an optional
path/query/fragment made of standard URL characters
(`A-Za-z0-9._~/?&=#:@+,;!*()-` and valid `%XX` hex escapes).
Characters such as `$`, `{`, `}`, quotes, backticks, backslashes,
whitespace, and control characters are rejected, as are self-redirects
back to `TUWUNEL_TRAEFIK_HOST`'s own root.

To disable the redirect again, set the variable back to blank and
reinstall:

```
make reconfigure var=TUWUNEL_ROOT_REDIRECT_URL=
make install
```

## Install

```
make install
```

Wait until the container is healthy:

```
watch make status
```

The image healthcheck is `tuwunel --health-check`. Compose sets
`stop_grace_period: 30m` because the first start after an upgrade can
run a RocksDB migration that must not be killed mid-write. During
that window the container reports `starting` for up to 30 minutes.
Leave it alone until it becomes `healthy`. Check progress with
`make logs-out`.

Open the homeserver URL (Tuwunel answers with a short greeting at
`/`):

```
make open
```

`GET /_tuwunel/server_version` is public and reports the Tuwunel
version. Local room-alias lookups such as `#admins:<server_name>`
are also part of the standard Matrix client API.

A default install starts with registration closed. `POST
/_matrix/client/v3/register` and
`GET /_matrix/client/v3/register/available` return 403, and
federation endpoints return 403. Create accounts with the admin
CLI instead of opening registration.

## First admin and later users

Install starts closed. The recommended bootstrap keeps registration
off:

1. Create your own admin account:

```
make create-admin user=alice
```

   Omit `password=` so the secret stays off the make command line,
   shell history, and process list. At a terminal, `make` prompts
   for a password; a blank answer lets Tuwunel generate a
   25-character password. With no terminal, Tuwunel generates the
   password. The one-shot container prints that password once. It
   is not stored in the instance env file. Usernames must be
   lowercase. For a non-default instance, add `instance=<name>`.
2. Sign in with Element, Cinny, or another Matrix client at
   `https://<TUWUNEL_TRAEFIK_HOST>` as that admin.
3. Add more people from the admin room `#admins:<server_name>`:

```
!admin users create-user bob
```

   Or create a local account from the workstation:

```
make create-user user=bob
```

RocksDB allows only one process to open the database. `make
create-admin` and `make create-user` stop the running `tuwunel`
service if needed, run
`tuwunel --maintenance --execute "users create-user ..." --execute "server shutdown"`
(and `users make-user-admin` for `create-admin`), then start the
service again. Clients reconnect after that short pause.

Admin commands run in the admin room with messages that start with
`!admin`. The official image has no shell, so `make shell` cannot
open a prompt inside the container.

### Optional token-gated registration

Leave this off unless you want clients to create their own
accounts. Then:

1. Open token-gated registration. This generates
   `TUWUNEL_REGISTRATION_TOKEN` if it is blank, mounts the token,
   and applies the change:

```
make enable-registration
```

2. Read the token yourself. It is stored in the instance env file
   and is not printed:

```
make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN
```

3. Register the account and enter the token when asked. If this is
   the first account on the server, it becomes the admin
   (`registration.grant_admin_to_first_user` is on by default).
4. When you are done inviting people, close registration:

```
make disable-registration
```

A client that tries to register without the token is offered the
`m.login.registration_token` stage and cannot finish. While
registration is open, `GET /_matrix/client/v3/register/available`
can tell an unauthenticated caller whether a username is taken.
Closing registration stops that endpoint.

Existing accounts keep working while registration is closed. The
token is omitted from the container while registration is closed, so
the token-validity endpoint stays off.

This project clears Tuwunel's default display-name suffix (`💕`).

## Optional upstream OIDC / SSO

Leave `TUWUNEL_OIDC_ENABLE=false` unless you want users to sign in
through an identity provider such as Authentik, Keycloak, or GitHub.
A default install emits no `TUWUNEL_IDENTITY_PROVIDER__*` variables.

When you turn SSO on, Tuwunel becomes an OIDC relying party. Element
Web and classic clients see an `m.login.sso` option. Because
`TUWUNEL_WELL_KNOWN_CLIENT` is already set, Tuwunel also starts its
built-in OIDC authorization server, and Element X can sign in through
that provider. Password login stays available unless you set
`TUWUNEL_OIDC_LOGIN_WITH_PASSWORD=false`.

Tuwunel v2.1.1 names for the optional login toggles:

| This project | Tuwunel v2 key | Default here |
| --- | --- | --- |
| `TUWUNEL_OIDC_LOGIN_WITH_PASSWORD` | `authentication.login.with_password` (legacy `login_with_password`) | `true` |
| `TUWUNEL_OIDC_AWARE_PREFERRED` | `authentication.login.oidc_aware_preferred` (legacy `oidc_aware_preferred`) | `false` |

`oidc_aware_preferred` stays false so OIDC-aware clients still show
password login. Set it true only if those clients should offer
next-generation login as the only method.

### Callback URL

Register this exact redirect URI with the provider:

```
https://<TUWUNEL_TRAEFIK_HOST>/_tuwunel/sso/callback/<CLIENT_ID>
```

If `PUBLIC_HTTPS_PORT` is not 443, include that port, matching
`TUWUNEL_WELL_KNOWN_CLIENT`. `make install` writes the same value to
`TUWUNEL_OIDC_CALLBACK_URL`, with the client ID percent-encoded in
the path. Traefik already forwards `/_tuwunel/` because this project
routes the whole homeserver host to Tuwunel.

**Never change `TUWUNEL_OIDC_CLIENT_ID` or `TUWUNEL_OIDC_ISSUER_URL`
after users have signed in.** Tuwunel stores identities against those
values. Changing either one orphans the existing links.

The client secret stays in the instance env file. The generated
Compose override contains only the placeholder
`${TUWUNEL_OIDC_CLIENT_SECRET}`. Store it with the silent prompt so
the value stays off the terminal, `ps`, and shell history:

```
make set-oidc-secret
```

`make set-oidc-secret` writes the secret in single quotes. Docker
Compose `--env-file` otherwise treats `$` as a variable and treats
a space followed by `#` as a comment, which would truncate values
such as `abc$def`, `abc$HOME`, and `abc #def`. Quoted storage
delivers those bytes unchanged to the container. A secret that
contains a single quote is rejected. Read the stored secret yourself:

```
make show-oidc-secret
```

`make dotenv_get var=TUWUNEL_OIDC_CLIENT_SECRET` prints the quoted
form stored in the env file.

Boolean flags such as `TUWUNEL_OIDC_ENABLE` expect lowercase `true`
or `false`.

### Safety defaults

* `TUWUNEL_OIDC_TRUSTED=false`. Set this true only for an IdP you
  self-host and fully control, such as Authentik or Keycloak. Never
  set it true for GitHub, Google, or any other public IdP: a matching
  claim would grant access to an existing Matrix account.
* `TUWUNEL_OIDC_UNIQUE_ID_FALLBACKS=false`. A private server errors
  instead of inventing an identity-derived username.
* `TUWUNEL_OIDC_REGISTRATION=false`. Tuwunel would otherwise create a
  Matrix account on first SSO sign-in even while
  `TUWUNEL_REGISTRATION_ENABLE=false`. Create local accounts first,
  then link them. Set this true if IdP users should be provisioned
  automatically.

On an untrusted provider, link an existing account before that user's
next SSO sign-in. In the admin room:

```
!admin query oauth associate <CLIENT_ID> @alice:<server_name> \
  --claim sub=<provider-subject>
```

Use `sub` when you can. Approvals live in memory, expire after 24
hours, and disappear on restart. The user must finish SSO in that
window.

### Enable SSO

1. Create the OAuth/OIDC application at the provider. For a
   d.rymcg.tech Authentik install, use `make configure-authentik`
   below instead of the admin UI. Otherwise copy the client ID into
   the instance env file. Do not paste the secret into chat, a
   ticket, or a `make reconfigure` command.
2. Set the brand, client ID, and issuer (when required), store the
   secret with the silent prompt, then install:

```
make reconfigure var=TUWUNEL_OIDC_BRAND=Authentik
make reconfigure var=TUWUNEL_OIDC_CLIENT_ID=<client_id>
make set-oidc-secret
make reconfigure var=TUWUNEL_OIDC_ISSUER_URL=https://authentik.example.com/application/o/tuwunel/
make reconfigure var=TUWUNEL_OIDC_ENABLE=true
make install
```

`make install` refuses to start SSO when `BRAND`, `CLIENT_ID`,
`CLIENT_SECRET`, or the derived callback URL is missing. Self-hosted
brands also need `TUWUNEL_OIDC_ISSUER_URL`. GitHub, GitLab, and Google
may leave the issuer blank so Tuwunel uses the built-in default.

Turn SSO off again with:

```
make reconfigure var=TUWUNEL_OIDC_ENABLE=false
make install
```

The identity-provider variables are then omitted from the container.

### Authentik

A [d.rymcg.tech Authentik](../authentik#readme) install in this Docker
context can create the OAuth2/OIDC provider and application from the
CLI. You do not need to click through the Authentik admin UI.

Install Authentik first (`make -C ../authentik install`). Then, in
this project:

```
make configure-authentik
make reconfigure var=TUWUNEL_OIDC_ENABLE=true
make install
```

`make configure-authentik` reads `TUWUNEL_TRAEFIK_HOST` and
`PUBLIC_HTTPS_PORT`, generates a client ID and secret when those
values are blank, and stores the secret with the same single-quoted
encoding as `make set-oidc-secret`. It then creates or updates a
confidential Authentik provider named `tuwunel` (or
`tuwunel-<instance>` for a non-default instance) with:

* Redirect URI matching `TUWUNEL_OIDC_CALLBACK_URL`:
  `https://<TUWUNEL_TRAEFIK_HOST>/_tuwunel/sso/callback/<percent-encoded-client-id>`
  (plus `:<PUBLIC_HTTPS_PORT>` when that port is not 443)
* Scopes `openid`, `profile`, and `email`
* Authorization flow `default-provider-authorization-implicit-consent`
* Invalidation flow `default-invalidation-flow`
* The install's self-signed signing key
* Issuer URL `https://<authentik-host>/application/o/<slug>/`
  including the trailing slash

The client secret and `AUTHENTIK_BOOTSTRAP_TOKEN` stay off the
command line, shell history, and terminal. Re-running
`make configure-authentik` updates the redirect URI and leaves an
existing client ID in place. Anyone who can sign in to Authentik can
complete this client's login; restrict access with Authentik policy
bindings if you need that. The command works with a remote `ssh://`
Docker context and with `DRT_ENV_DIR`.

Discovery for that client:

```
https://id.example.com/application/o/tuwunel/.well-known/openid-configuration
```

Add `:${PUBLIC_HTTPS_PORT}` when that port is not 443.

If Authentik is **not** the d.rymcg.tech install in this context,
create the application in the Authentik admin UI instead. Use an
OAuth2/OpenID provider with a confidential client, the same redirect
URI, and the issuer URL above. Then:

```
make reconfigure var=TUWUNEL_OIDC_BRAND=Authentik
make reconfigure var=TUWUNEL_OIDC_CLIENT_ID=<client_id>
make set-oidc-secret
make reconfigure var=TUWUNEL_OIDC_ISSUER_URL=https://authentik.example.com/application/o/tuwunel/
make reconfigure var=TUWUNEL_OIDC_ENABLE=true
make install
```

Set `TUWUNEL_OIDC_TRUSTED=true` only if this Authentik instance is
yours and Authentik usernames should unlock matching Matrix accounts.

### Keycloak

Create a confidential client.

* Valid redirect URI:
  `https://<TUWUNEL_TRAEFIK_HOST>/_tuwunel/sso/callback/<CLIENT_ID>`
* Issuer URL: `https://<keycloak-host>/realms/<realm>`

```
make reconfigure var=TUWUNEL_OIDC_BRAND=Keycloak
make reconfigure var=TUWUNEL_OIDC_CLIENT_ID=<client_id>
make set-oidc-secret
make reconfigure var=TUWUNEL_OIDC_ISSUER_URL=https://sso.example.com/realms/myrealm
make reconfigure var=TUWUNEL_OIDC_ENABLE=true
make install
```

Set `TUWUNEL_OIDC_TRUSTED=true` only for a Keycloak realm you control.

### GitHub

Create a GitHub OAuth App.

* Authorization callback URL:
  `https://<TUWUNEL_TRAEFIK_HOST>/_tuwunel/sso/callback/<CLIENT_ID>`
* Leave `TUWUNEL_OIDC_ISSUER_URL` blank. Brand `GitHub` already has
  the issuer and discovery path.
* Keep `TUWUNEL_OIDC_TRUSTED=false`.

```
make reconfigure var=TUWUNEL_OIDC_BRAND=GitHub
make reconfigure var=TUWUNEL_OIDC_CLIENT_ID=<github_client_id>
make set-oidc-secret
make reconfigure var=TUWUNEL_OIDC_ISSUER_URL=
make reconfigure var=TUWUNEL_OIDC_ENABLE=true
make install
```

GitHub is a public IdP. Link existing Matrix users with
`!admin query oauth associate` rather than trusting GitHub claims.

See Tuwunel's
[identity provider guide](https://github.com/matrix-construct/tuwunel/blob/v2.1.1/docs/authentication/providers.md)
and the
[OIDC server guide](https://github.com/matrix-construct/tuwunel/blob/v2.1.1/docs/authentication/oidc-server.md).

## Clients

Point any Matrix client at `https://<TUWUNEL_TRAEFIK_HOST>`:

* Element Web, Element Desktop, and classic Element Android/iOS
* [Cinny](https://cinny.in/)
* Other clients that speak the Matrix client-server API

Element X uses next-generation Matrix login. Tuwunel's built-in OIDC
authorization server starts when `well_known.client` is set and either
`authentication.oidc.native_auth` is true or at least one upstream
identity provider is configured. A default install leaves both off, so
Element X cannot sign in until you enable SSO as described below.
Classic Element, Cinny, and other clients keep using password login.

If `PUBLIC_HTTPS_PORT` is not 443, include that port in the
homeserver URL. `make install` writes the matching
`TUWUNEL_WELL_KNOWN_CLIENT` value.

Voice and video calls between clients on this server work without
federation. Legacy 1:1 TURN is not wired here; the existing
[coturn](../coturn#readme) project can provide a relay if you add
Tuwunel's `turn.uris` / `turn.secret` settings yourself. Element Call
and Element X use MatrixRTC/LiveKit rather than TURN alone.

## Pairing with maubot

[maubot](../maubot#readme) is the Matrix bot manager already in this
repository.

1. Install Tuwunel and create a dedicated bot account that has
   **never logged in**. Registering the bot in Element or Cinny logs
   it in immediately, which breaks maubot's first-login encryption
   setup. From the admin room:

   ```
   !admin users create-user maubot <password>
   ```

   Or, without opening registration:

   ```
   make create-user user=maubot
   ```

   Omit `password=` here as well. At a terminal, enter the bot
   password at the prompt. `make create-user` never grants server
   admin, including when it creates the first account.

2. Install maubot. When `make config` asks for `MATRIX_HOMESERVER`,
   enter `TUWUNEL_TRAEFIK_HOST`. If `PUBLIC_HTTPS_PORT` is not 443,
   append `:<port>`. Do **not** enter `TUWUNEL_SERVER_NAME` when that
   name is only used for well-known delegation: maubot calls
   `https://<MATRIX_HOMESERVER>/_matrix/...` directly, and the
   delegated host only serves `/.well-known/matrix`.
3. Run `make login` in the maubot project and sign in as that bot
   user.

Keep federation off if the bot only needs to talk to users on this
homeserver.

## RAM sizing and cache tuning

Tuwunel is much lighter than Synapse, but RocksDB caches grow with
CPU count. Defaults are roughly:

* `rocksdb.cache_capacity_mb`: `128 + (64 * cores)` megabytes
* `rocksdb.write_buffer_capacity_mb`: `48 + (4 * cores)` megabytes
* `cache.capacity_modifier`: `1.0`

A 1–2 GB VPS should leave headroom for Traefik and the rest of the
stack. Optional knobs in `.env-dist` (blank means "use the Tuwunel
default"):

| `.env` variable | Tuwunel v2 key | Environment variable |
| --- | --- | --- |
| `TUWUNEL_CACHE_CAPACITY_MODIFIER` | `cache.capacity_modifier` | `TUWUNEL_CACHE__CAPACITY_MODIFIER` |
| `TUWUNEL_ROCKSDB_CACHE_CAPACITY_MB` | `rocksdb.cache_capacity_mb` | `TUWUNEL_ROCKSDB__CACHE_CAPACITY_MB` |

Older Conduit / Conduwuit / Tuwunel 1.x names such as
`cache_capacity_modifier` and `db_cache_capacity_mb` still exist as
aliases in 2.x. This project sets the v2 keys.

Example for a small VPS:

```
make reconfigure var=TUWUNEL_CACHE_CAPACITY_MODIFIER=0.5
make reconfigure var=TUWUNEL_ROCKSDB_CACHE_CAPACITY_MB=64
make install
```

`TUWUNEL_RUNTIME_GC_MUZZY` is a hidden runtime flag. It only changes
jemalloc muzzy decay on hosts with 8 or more CPU cores. On a typical
small VPS both `true` and `false` are no-ops, so this project does
not recommend it for RAM sizing.

## Configuration keys used here

Tuwunel v2 reads `[global.<section>]` tables. Environment variables
are `TUWUNEL_` plus the key path with `__` between levels:

| Purpose | v2 key | Container env |
| --- | --- | --- |
| Server name | `server_name` | `TUWUNEL_SERVER_NAME` |
| Database path | `database_path` | `TUWUNEL_DATABASE_PATH` |
| Federation | `federation.enable` | `TUWUNEL_FEDERATION__ENABLE` |
| New-room federation | `rooms.federate_by_default` | `TUWUNEL_ROOMS__FEDERATE_BY_DEFAULT` |
| Admin-room federation | `admin.room.federate` | `TUWUNEL_ADMIN__ROOM__FEDERATE` |
| Registration | `registration.enable` | `TUWUNEL_REGISTRATION__ENABLE` |
| Registration token | `registration.token` | `TUWUNEL_REGISTRATION__TOKEN` |
| Display-name suffix | `registration.displayname_suffix` | `TUWUNEL_REGISTRATION__DISPLAYNAME_SUFFIX` |
| Profile auth | `profile.require_auth` | `TUWUNEL_PROFILE__REQUIRE_AUTH` |
| Listen address | `http.listen.address` | `TUWUNEL_HTTP__LISTEN__ADDRESS` |
| Listen port | `http.listen.port` | `TUWUNEL_HTTP__LISTEN__PORT` |
| Client well-known | `well_known.client` | `TUWUNEL_WELL_KNOWN__CLIENT` |
| Server well-known | `well_known.server` | `TUWUNEL_WELL_KNOWN__SERVER` |
| Client IP | `http.ip_source` | `TUWUNEL_HTTP__IP_SOURCE` |
| SSO provider brand | `identity_provider.brand` | `TUWUNEL_IDENTITY_PROVIDER__0__BRAND` |
| SSO client ID | `identity_provider.client_id` | `TUWUNEL_IDENTITY_PROVIDER__0__CLIENT_ID` |
| SSO client secret | `identity_provider.client_secret` | `TUWUNEL_IDENTITY_PROVIDER__0__CLIENT_SECRET` |
| SSO issuer URL | `identity_provider.issuer_url` | `TUWUNEL_IDENTITY_PROVIDER__0__ISSUER_URL` |
| SSO callback URL | `identity_provider.callback_url` | `TUWUNEL_IDENTITY_PROVIDER__0__CALLBACK_URL` |
| SSO default provider | `identity_provider.default` | `TUWUNEL_IDENTITY_PROVIDER__0__DEFAULT` |
| SSO trusted claims | `identity_provider.trusted` | `TUWUNEL_IDENTITY_PROVIDER__0__TRUSTED` |
| SSO unique ID fallbacks | `identity_provider.unique_id_fallbacks` | `TUWUNEL_IDENTITY_PROVIDER__0__UNIQUE_ID_FALLBACKS` |
| SSO account creation | `identity_provider.registration` | `TUWUNEL_IDENTITY_PROVIDER__0__REGISTRATION` |
| Password login | `authentication.login.with_password` | `TUWUNEL_AUTHENTICATION__LOGIN__WITH_PASSWORD` |
| Prefer OIDC login | `authentication.login.oidc_aware_preferred` | `TUWUNEL_AUTHENTICATION__LOGIN__OIDC_AWARE_PREFERRED` |
| Fail on unknown keys | `configuration.error_on_unknown_opts` | `TUWUNEL_CONFIGURATION__ERROR_ON_UNKNOWN_OPTS` |

The SSO and login-toggle rows are emitted only while
`TUWUNEL_OIDC_ENABLE=true`. Boolean flags expect lowercase `true` or
`false`.

See the
[example config](https://matrix-construct.github.io/tuwunel/configuration/examples.html)
and the
[Docker guide](https://matrix-construct.github.io/tuwunel/deploying/docker.html).

## Backup

The `tuwunel-data` volume holds the RocksDB database and uploaded
media. The container is labeled
`backup-volume.stop-during-backup=true` so
[backup-volume](../backup-volume#readme) stops it for a consistent
copy. Keep `stop_grace_period: 30m` in mind: a backup that stops the
container may wait while a migration finishes.

## Upgrade

Bump `TUWUNEL_IMAGE` in the instance env file to a newer stable tag,
then `make install`. Do not stop or kill the container while
`make status` still says `starting` after that install.
