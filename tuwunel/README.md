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
  (`TUWUNEL_ALLOW_FEDERATION=false`).
* Open registration without a token is off. `make config` generates
  `TUWUNEL_REGISTRATION_TOKEN`. The first account created with that
  token becomes the server admin.
* Traefik terminates HTTPS on `TUWUNEL_TRAEFIK_HOST`. There is no
  Traefik OAuth2 or HTTP basic-auth middleware on this host. Matrix
  clients and federation authenticate with Matrix itself on
  `/_matrix/*` and `/.well-known/matrix/*`. A Traefik login wall on
  those paths would break Element, Cinny, and other clients.

Tuwunel serves its own `/.well-known/matrix/client` response. When
federation is on it also serves `/.well-known/matrix/server` pointing
at `<TUWUNEL_TRAEFIK_HOST>:<PUBLIC_HTTPS_PORT>` (usually `:443`), so
port 8448 does not need to be published.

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
  serve `/.well-known/matrix` on `ROOT_DOMAIN`.

It generates a registration token when
`TUWUNEL_REGISTRATION_TOKEN` is blank. The token is stored in the
instance env file. Read it yourself with:

```
make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN
```

### `server_name` is permanent

Tuwunel records `server_name` in the database on first boot. A later
start with a different name is refused. Changing it means
`make destroy` (this deletes the volume) and starting over. Choose
the name before the first `make install`.

### Private by default, and how to enable federation

Leave `TUWUNEL_ALLOW_FEDERATION=false` for a private server. Local
users can still chat with each other. Other homeservers cannot join
rooms or exchange events, and `/.well-known/matrix/server` returns
404.

To federate:

```
make reconfigure var=TUWUNEL_ALLOW_FEDERATION=true
make install
```

Or run `make enable-federation`. After that, Tuwunel publishes
`well_known.server` as `<host>:<PUBLIC_HTTPS_PORT>`. Other servers
reach federation on the same HTTPS port Traefik already uses.
Confirm with:

```
PORT=$(make -C .. dotenv_get var=PUBLIC_HTTPS_PORT)
curl -sS "https://tuwunel.example.com:${PORT}/.well-known/matrix/server"
curl -sS "https://tuwunel.example.com:${PORT}/_matrix/federation/v1/version"
```

Turn federation off again with `make disable-federation`. Tuwunel
documents that disabling federation after a server has already
federated can leave rooms in a broken state. Prefer leaving it off
from the start if you want a private server.

### Optional `@user:rootdomain` delegation

If you want IDs like `@alice:example.com` while Tuwunel is hosted at
`tuwunel.example.com`:

1. Set `TUWUNEL_SERVER_NAME=example.com` **before first boot**.
2. Set `TUWUNEL_DELEGATE_ROOT_DOMAIN=true`.
3. Make sure `example.com` already has DNS and a Traefik certificate
   on this server.
4. Run `make install`.

Traefik then routes
`Host(tuwunel.example.com) || (Host(example.com) && PathPrefix(/.well-known/matrix))`
to Tuwunel. Clients that start from `example.com` discover
`https://tuwunel.example.com`. See Tuwunel's
[root domain delegation](https://matrix-construct.github.io/tuwunel/deploying/root-domain-delegation.html)
guide.

If something else already serves `ROOT_DOMAIN`, do not enable this
flag. Publish the two well-known JSON documents on that site instead.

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

## First user and the registration token

Registration stays token-gated. A client that tries to register
without the token is offered the `m.login.registration_token` stage
and cannot finish.

1. Read the token with
   `make dotenv_get var=TUWUNEL_REGISTRATION_TOKEN`.
2. In Element, Cinny, or another Matrix client, choose this
   homeserver (`https://<TUWUNEL_TRAEFIK_HOST>`).
3. Register the first account and enter the token when asked.
   That first user becomes the server admin
   (`registration.grant_admin_to_first_user` is on by default).
4. Share the same token with people who should create accounts.
5. When you are done inviting people, close registration:

```
make disable-registration
```

Turn it back on later with `make enable-registration`. Existing
accounts keep working while registration is closed.

Admin commands run in the admin room `#admins:<server_name>` with
messages that start with `!admin`. The official image has no shell,
so `make shell` cannot open a prompt inside the container.

## Clients

Point any Matrix client at `https://<TUWUNEL_TRAEFIK_HOST>`:

* [Element](https://element.io/) (web, desktop, Android, iOS)
* [Cinny](https://cinny.in/)
* Other clients that speak the Matrix client-server API

If `PUBLIC_HTTPS_PORT` is not 443, include that port in the
homeserver URL. `make install` writes the matching
`TUWUNEL_WELL_KNOWN_CLIENT` value.

Voice and video calls between clients on this server work without
federation. Calls that need a TURN relay can use the existing
[coturn](../coturn#readme) project.

## Pairing with maubot

[maubot](../maubot#readme) is the Matrix bot manager already in this
repository.

1. Install Tuwunel and register a dedicated bot account with the
   registration token (for example `maubot`).
2. Install maubot. When `make config` asks for `MATRIX_HOMESERVER`,
   enter `TUWUNEL_TRAEFIK_HOST` (or `TUWUNEL_SERVER_NAME` if you
   delegated the root domain).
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
| `TUWUNEL_RUNTIME_GC_MUZZY` | runtime flag | `TUWUNEL_RUNTIME_GC_MUZZY` |

Older Conduit / Conduwuit / Tuwunel 1.x names such as
`cache_capacity_modifier` and `db_cache_capacity_mb` still exist as
aliases in 2.x. This project sets the v2 keys.

Example for a small VPS:

```
make reconfigure var=TUWUNEL_CACHE_CAPACITY_MODIFIER=0.5
make reconfigure var=TUWUNEL_ROCKSDB_CACHE_CAPACITY_MB=64
make reconfigure var=TUWUNEL_RUNTIME_GC_MUZZY=true
make install
```

`TUWUNEL_RUNTIME_GC_MUZZY=true` returns jemalloc memory to the OS
more eagerly. The runtime already defaults that way on hosts with
fewer than 8 cores. `false` keeps RSS high and reduces page faults.

## Configuration keys used here

Tuwunel v2 reads `[global.<section>]` tables. Environment variables
are `TUWUNEL_` plus the key path with `__` between levels:

| Purpose | v2 key | Container env |
| --- | --- | --- |
| Server name | `server_name` | `TUWUNEL_SERVER_NAME` |
| Federation | `federation.enable` | `TUWUNEL_FEDERATION__ENABLE` |
| Registration | `registration.enable` | `TUWUNEL_REGISTRATION__ENABLE` |
| Registration token | `registration.token` | `TUWUNEL_REGISTRATION__TOKEN` |
| Listen address | `http.listen.address` | `TUWUNEL_HTTP__LISTEN__ADDRESS` |
| Client well-known | `well_known.client` | `TUWUNEL_WELL_KNOWN__CLIENT` |
| Server well-known | `well_known.server` | `TUWUNEL_WELL_KNOWN__SERVER` |
| Client IP | `http.ip_source` | `TUWUNEL_HTTP__IP_SOURCE` |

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
