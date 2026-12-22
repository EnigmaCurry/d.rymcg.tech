# Authentik

[Authentik](https://goauthentik.io/) is the OIDC identity provider for
oauth2-proxy and for Forgejo login. This project runs one Authentik
server, its worker, and PostgreSQL. See
[issue #800](https://github.com/EnigmaCurry/d.rymcg.tech/issues/800).

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

One Authentik instance per Docker context. `make instance` is refused,
and so is `make config` / `make install` for any instance other than
`default`.

Nothing sits in front of Authentik except the IP allowlists. No HTTP
basic auth, no oauth2-proxy, no mTLS. oauth2-proxy will call the
discovery and token URLs on the public name, so that name has to answer
without another login, and `AUTHENTIK_IP_SOURCERANGE` must include the
address those calls come from (the server's own public address, when
they leave the machine and come back through Traefik).

## Config

```
make config
```

This asks for the domain (default `id.${ROOT_DOMAIN}`), the akadmin
email, the oauth2-proxy and Forgejo hostnames used as OAuth redirect
targets, whether every user must enroll WebAuthn or TOTP, and the extra
CIDR allowlist for `/if/admin` and `/api/v3/admin`. It writes
`.env_${DOCKER_CONTEXT}_default` and generates the signing key, database
password, bootstrap API token, and the two OAuth client id/secret pairs.

`AUTHENTIK_REQUIRE_MFA` is per install, not per user. `true` makes the
default login flow send anyone without a WebAuthn or TOTP device through
enrollment. `false` leaves Authentik's default (a user with no device
continues).

The admin allowlist is in addition to `AUTHENTIK_IP_SOURCERANGE`. A
client must match both. `0.0.0.0/0` adds no further restriction. It
applies only to `/if/admin` and `/api/v3/admin`. Login
(`/api/v3/flows/executor/`), `/api/v3/root/config/`,
`/api/v3/core/brands/current/`, the user interface (`/if/user/`), and
OIDC (`/application`) stay on the shared allowlist. `make smoke` checks
the rendered Traefik rule. It does not send a request through Traefik.

## Install

```
make install
```

The first install generates a password for `akadmin`, prints it once,
and stores only a Django password hash. Authentik reads that hash on
first startup and does not keep the password. Later installs leave the
account alone.

```
## Authentik akadmin account ready (hash):
##   URL:      https://id.example.com/if/admin/
##   Username: akadmin
##   Password: ...
```

If hashing cannot run, the same password is stored in
`AUTHENTIK_BOOTSTRAP_PASSWORD` instead (the line says `plaintext
fallback`) and install prints a warning. That value stays in the env
file and in `docker inspect` until you remove it. After akadmin has
logged in once:

```
make clear-bootstrap-password
```

That blanks the variable and recreates the server and worker. Do not
set the password and the hash together. Authentik rejects the
combination. Do not clear the password before the first startup, or
akadmin is never created.

`make open` opens `/if/admin/`.

## Users

People are added in the admin UI (or later, by the import tool) with no
password. Hand them a one-time link:

```
make recovery-link user=NAME
make recovery-link user=NAME minutes=60
```

`minutes` defaults to 1440 (one day). Authentik 2025.10 and later count
that argument in minutes. The link signs in as that user and skips the
password and the MFA stage, so treat it as a secret and keep it short.

`./api.sh /api/v3/core/users/` calls the API with
`AUTHENTIK_BOOTSTRAP_TOKEN` from the env file. That token is the
first-start akadmin token (`authentik-bootstrap-token`): it is a
full admin credential, and it is also in the container environment
until you rotate it.

```
make rotate-token
```

This sets a new key, writes it to the env file (it is not printed),
and recreates the server and worker so `docker inspect` drops the old
key. The previous key stops working. `./api.sh` reads the new key
from the env file. `make` blueprint apply uses `ak apply_blueprint`
inside the worker and does not use the token. Do not blank
`AUTHENTIK_BOOTSTRAP_TOKEN` if you still want `./api.sh`; rotation is
how a key is retired.

## What the blueprint creates

* Groups `forgejo-users` and `forgejo-admins` (names are the
  `AUTHENTIK_FORGEJO_*_GROUP` settings).
* An OAuth client `oauth2-proxy` with no group binding. Anyone who
  can sign in to Authentik can complete that client's login.
  Per-app allow and deny stays in each app's headauth middleware
  (`X-Auth-Request-Groups`). Its invalidation flow is
  `default-invalidation-flow` (User Logout). Signing out of
  oauth2-proxy ends the Authentik session. The provider default,
  `default-provider-invalidation-flow`, does not.
* An OAuth client `forgejo`, bound to `forgejo-users` and
  `forgejo-admins` (`policy_engine_mode: any`, so either group can
  open it). The redirect is
  `https://<forgejo host>/user/oauth2/authentik/callback`. It uses
  the same invalidation flow, so signing out of Forgejo also ends
  the Authentik session.
* An email scope `d-rymcg-tech email` that returns `email_verified`
  true. The stock scope returns false, and oauth2-proxy rejects that.
  This is only sound because there is no self-enrollment: an
  administrator sets every address. Do not turn on signup.

Client ids and secrets are the ones generated in this project's env
file, so a later oauth2-proxy config can read them instead of asking
you to paste them.

Discovery for the oauth2-proxy client:

```
https://id.example.com/application/o/oauth2-proxy/.well-known/openid-configuration
```

The issuer has a trailing slash. Add `:${PUBLIC_HTTPS_PORT}` when that
port is not 443.

The blueprint does not create clients for optional apps such as
Tuwunel. After this stack is up, `make -C ../tuwunel configure-authentik`
creates or updates that homeserver's confidential OIDC provider and
application. See [tuwunel/README.md](../tuwunel/README.md).

## Notes

PostgreSQL is `postgres:18-alpine`. The volume is mounted at
`/var/lib/postgresql` (PostgreSQL 18's data directory lives under that
path). There is no Redis.

The containers stay on UTC and do not mount zoneinfo. Authentik warns
that a container timezone breaks OAuth and SAML. That is an exception
to the usual `TZ` / `HOST_ZONEINFO` rule. The UI localizes times itself.

There is no Docker socket. The embedded outpost is disabled.

`make shell` opens server, worker, or postgres. `make logs` follows
logs, as in every other project.

A local end-to-end check that builds, boots, and removes a throwaway
stack:

```
make smoke
```

It refuses to run when `.env_${DOCKER_CONTEXT}_default` already exists.

An install that already exists picks up the logout flow on the next
`make install`, or immediately with `make ensure-invalidation-flow`.

Post-logout redirect URIs (`redirect_uri_type: logout`, Authentik
2026.5+) are still unset. End-session opens the invalidation flow;
that flow's User Logout stage is what ends the session. User import
and the group migration are later work.

## Backups

`backup-volume` runs a `backup-volume.archive-pre` command in the `postgres`
container that writes `authentik.dump` and `globals.sql` to the
`authentik_database_dump` volume. Include `authentik_database_dump` in
`BACKUP_VOLUMES` and do **not** include the raw `authentik_database` volume.
Restore with `psql -f globals.sql` followed by
`pg_restore -Fc -d <db> authentik.dump`. Restore into a new, empty database:
`pg_restore` into an existing one reports duplicate-object errors (add
`--clean --if-exists` to overwrite).
