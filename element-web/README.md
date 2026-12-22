# Element Web

[Element Web](https://github.com/element-hq/element-web) is the official
Matrix web client. This project runs the official
`vectorim/element-web` image behind Traefik and writes a private
`config.json` for a self-hosted homeserver.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

Host Element Web on its own domain, separate from the homeserver.
Sharing a hostname with the Matrix client API is an XSS risk; see the
[upstream notes](https://github.com/element-hq/element-web/blob/v1.12.38/apps/web/README.md).

## Config

```
make config
```

This asks for:

* The Element Web domain (`ELEMENT_WEB_TRAEFIK_HOST`).
* The homeserver client URL (`ELEMENT_WEB_HOMESERVER_BASE_URL`).
* The Matrix server name (`ELEMENT_WEB_HOMESERVER_SERVER_NAME`), which
  is the domain in user IDs such as `@alice:example.com`.

Answers are saved in `.env_{DOCKER_CONTEXT}_{INSTANCE}`.

`make install` renders `config.json` from those values into a Docker
Compose config and mounts it at `/app/config.json` in the container.
The official image copies that file to `/tmp/element-web-config` and
serves it at `/config.json`. Compose sends the config content to the
Docker daemon, so this works on a remote `ssh://` context. A bind
mount of a file that exists only on the workstation would not.

The container listens on port 8080 (`ELEMENT_WEB_PORT`). The image
runs as the unprivileged `nginx` user, and the default image port 80
cannot bind after capabilities are dropped.

### Private defaults

The generated `config.json` is locked to the homeserver you configure:

* `default_server_config["m.homeserver"]` uses
  `ELEMENT_WEB_HOMESERVER_BASE_URL` and
  `ELEMENT_WEB_HOMESERVER_SERVER_NAME`.
* `disable_guests` is true (`ELEMENT_WEB_DISABLE_GUESTS`).
* `disable_3pid_login` is true (`ELEMENT_WEB_DISABLE_3PID_LOGIN`).
* `disable_custom_urls` is true (`ELEMENT_WEB_DISABLE_CUSTOM_URLS`).
  Set that variable to `false` if users should be allowed to type a
  different homeserver URL.
* `room_directory.servers` is empty, so the room directory does not
  default to `matrix.org`.
* Telemetry, analytics, and crash reporting keys are omitted
  (`posthog`, `piwik`, `sentry`, `bug_report_endpoint_url`).
* Third-party integration manager URLs are omitted
  (`integrations_ui_url`, `integrations_rest_url`,
  `integrations_widgets_urls`).
* No identity server is configured.

Change a value in the env file, then run `make install` so the
Compose config and container are recreated. The same homeserver and
privacy values are also passed into the container environment, which
the image ignores, so Compose recreates the service when those inputs
change.

### Pair with a tuwunel homeserver

Install a Matrix homeserver first, for example a `tuwunel` instance
on this same d.rymcg.tech context. Point Element Web at that
homeserver's public client URL.

Read the public HTTPS port from the root context config:

```
d.rymcg.tech dotenv_get var=PUBLIC_HTTPS_PORT
d.rymcg.tech dotenv_get var=ROOT_DOMAIN
```

If `PUBLIC_HTTPS_PORT` is `443` and tuwunel is published at
`matrix.example.com`, with user IDs on the delegated name
`example.com`:

```
ELEMENT_WEB_HOMESERVER_BASE_URL=https://matrix.example.com
ELEMENT_WEB_HOMESERVER_SERVER_NAME=example.com
```

If `PUBLIC_HTTPS_PORT` is not `443`, include that port in the client
URL. For port `8443`:

```
ELEMENT_WEB_HOMESERVER_BASE_URL=https://matrix.example.com:8443
ELEMENT_WEB_HOMESERVER_SERVER_NAME=example.com
```

The browser loads Element Web from `ELEMENT_WEB_TRAEFIK_HOST` and
then calls `ELEMENT_WEB_HOMESERVER_BASE_URL`. The homeserver must
allow that Element origin (CORS) and must serve a valid TLS
certificate for the homeserver host.

When the server name and the homeserver host are the same, set both
values to that host. For `matrix.example.com` on port `8443`:

```
ELEMENT_WEB_HOMESERVER_BASE_URL=https://matrix.example.com:8443
ELEMENT_WEB_HOMESERVER_SERVER_NAME=matrix.example.com
```

Delegated names need `https://example.com/.well-known/matrix/client`
(or the equivalent on the tuwunel host) so other clients can discover
the same `base_url`. Element Web uses the `base_url` in `config.json`
directly.

Any other Matrix homeserver works the same way: set the client URL
and the server name.

### Authentication and Authorization

See [AUTH.md](../AUTH.md) for information on adding external authentication on
top of your app.

Sentry authentication on Element Web is separate from Matrix login.
Users still sign in to the homeserver with their Matrix account.

## Install

```
make install
```

## Open

```
make open
```

This will automatically open the page in your web browser, and will
prefill the HTTP Basic Authentication password if you enabled it
(and chose to store it in `passwords.json`).

## Destroy

```
make destroy
```

This completely removes the container. Element Web stores session
state in the browser, so there is no server-side data volume.
