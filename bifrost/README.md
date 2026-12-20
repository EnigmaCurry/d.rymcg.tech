# Bifrost

[Bifrost](https://github.com/maximhq/bifrost) is an LLM gateway. You put
it in front of [llama.cpp](../llama-cpp#readme) and
[vLLM](../vllm#readme) and hand out one OpenAI-compatible API.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech)
project. If you are new to d.rymcg.tech, read the
[main README.md](../README.md) first.

You get:

* One `/v1` endpoint on `BIFROST_TRAEFIK_HOST` for every backend you
  attach.
* Virtual keys with an optional expiry and an optional token budget.
  `TTL=forever` issues a key that does not expire (`TTL=never` is an
  alias). `TOKENS=unlimited` issues a key with no token cap. A key
  that has used its budget gets `429`. A key past its expiry gets
  `403`.
* An optional admin UI on its own hostname, where you sign in with
  Bifrost's own admin account. Sentry auth, when you enable it, sits
  only on that host.

## Config

```
make config
```

Your answers are saved in `.env_{DOCKER_CONTEXT}_{INSTANCE}`.

`make config` asks for:

* The inference domain (`BIFROST_TRAEFIK_HOST`). Traefik routes only
  `PathPrefix(/v1)` on this host. Clients authenticate with a virtual
  key. Sentry auth is not applied here.
* Whether to publish the admin UI. This defaults to no
  (`BIFROST_ADMIN_ENABLED=false`). If you say yes, it asks for
  `BIFROST_ADMIN_TRAEFIK_HOST`, then
  `BIFROST_ADMIN_IP_SOURCERANGE` (default `0.0.0.0/0`; narrow it, for
  example to `192.168.1.0/24`, before you publish the admin host),
  then sentry auth for that host: No, OAuth2 (and, if you choose
  OAuth2, the authorized group), or mTLS. See [AUTH.md](../AUTH.md).
  If you say no, it skips the admin host, the admin IP range, and
  sentry auth. OAuth2 or mTLS values left in the env file are ignored
  while the admin UI is off.
* `BIFROST_CORS_ALLOWED_ORIGINS`, the browser origins Bifrost stores
  as `client.allowed_origins`. Blank means
  `https://<BIFROST_ADMIN_TRAEFIK_HOST>` when the admin UI is on, plus
  `https://<BIFROST_TRAEFIK_HOST>`. Add more as a comma-separated list.
  `*` is the image default, and the admin UI keeps asking you to
  replace it, so it is used only when you type it.
* `BIFROST_LOG_RETENTION_DAYS`, how many days Bifrost keeps request
  logs. The default is 7. The minimum is 1.
* Which running llama.cpp instance and which running vLLM instance to
  register, or the origins by hand if you skip them.
* `BIFROST_BACKEND_NETWORK` (for example `llm-backends`) and
  `BIFROST_BACKEND_ALIAS` (default `bifrost`).

It generates `BIFROST_ADMIN_USERNAME`, `BIFROST_ADMIN_PASSWORD`, and a
setup token. The password and the setup token are not printed. The
password has to be at least 12 characters and include an uppercase
letter, a lowercase letter, a digit, and a special character.

`BIFROST_IP_SOURCERANGE` is the allowlist on the inference router only
(default `0.0.0.0/0`). It is separate from
`BIFROST_ADMIN_IP_SOURCERANGE`. Set it in the env file; `make config`
does not ask for it.

### Backends

Each llama.cpp or vLLM server is its own provider. The provider name
is `<host>-llama` or `<host>-vllm`. When the instance is not
`default`, the instance is added: `mrfusion-docker-nvidia-llama-qwen4`.
Clients send that name, a slash, and the model id:

```
mrfusion-docker-nvidia-llama/qwen4-35b-a3b-abliterated-q8_0
mrfusion-docker-nvidia-vllm/Qwen/Qwen3
otherserver-vllm/Qwen/Qwen3
```

`BIFROST_PROVIDER_HOST` is the `<host>` for servers on this machine.
`make config` asks for it. The default is the Docker context name,
the same name the env file is keyed by. `mrfusion-docker-nvidia`
stays `mrfusion-docker-nvidia`. You can type a different label.

`make config` registers every llama.cpp and vLLM instance on this
Docker context whose containers are running. Stopped instances are
counted, not registered. A private backend is reached at
`http://<alias>:<port>` on `BIFROST_BACKEND_NETWORK`. A public one is
reached at its Traefik URL. The API token is copied and is not
printed. A backend with no token is skipped.

A server on another machine is a remote backend:

```
make backend-add URL=https://vllm.otherserver.example.com APP=vllm TOKEN=...
make backend-list
make backend-remove NAME=otherserver-vllm
```

`make backend-add` asks for the URL, llama.cpp or vLLM, the provider
name (default from the URL host), and the token. The token is not
printed. `make backend-list` shows the name, URL, and whether a token
is set. Then run `make install`.

Those backends are stored in one `BIFROST_BACKENDS` line. Each record
is `name|app|url|model|private|source`, and records are separated by
commas. The token is not in that line. It is kept in
`BIFROST_BACKEND_TOKENS` and is not printed. An older env file that
still has `BIFROST_BACKEND_<SLUG>_*` keys is folded into this line the
next time you run `make config`, and those keys are removed.

Private URLs (a Docker name such as `llama`, or an RFC1918 address)
are registered with Bifrost's private-network dialing. A public
hostname is not. Those fields are sent with the admin login. Bifrost
rejects them when dashboard auth is not in use.

`make models` asks every backend for its model list and prints the
names clients send, grouped by provider. An unreachable remote is a
warning. The rest of the list is still printed.

## Install

```
make install
```

This creates `BIFROST_BACKEND_NETWORK` when you set it, starts the
container, and runs `make provision`.

## Provision

```
make provision
```

`make install` already runs this. Run it again after you change a
backend URL, model, or token, or the CORS list. It creates the Bifrost
admin account on first run, writes `client.allowed_origins` from
`BIFROST_CORS_ALLOWED_ORIGINS` (or the host default when that is
blank), and registers whichever backends have a URL. A later install
sends the same client config again and leaves the other client fields
in place. When that write sets Bifrost's restart flag, install restarts
the container and waits until the flag is gone. The admin checklist
treats that origin list as done. It also treats dashboard login and
inference auth as done. The "add a provider key" step stays until a
backend with a token is registered.

## Restart

```
make restart
```

Bifrost stores a restart flag in its config database and returns it as
`restart_required` on `GET /api/config`. Process start clears it.
Changing allowed origins, allowed headers, the initial pool size,
request logging, the max body size, or Prometheus labels in the admin
UI sets the flag and shows "Restart required" until you run
`make restart`. `make install` does that restart itself when provision
is what set the flag.

## Keys

```
make models
make keys
```

`make models` asks each configured backend for `/v1/models` and prints
the names you send to Bifrost, prefixed with the provider
(`mrfusion-docker-nvidia-llama/...`, `otherserver-vllm/...`).

```
make keys
```

`make key` is the same menu. It offers create, list, info, extend,
topup, and revoke. `make help` lists these targets.

You can also run a target directly. With a terminal and no arguments,
it asks for what it needs. `NAME=`, `TTL=`, `TOKENS=`, and `MODELS=`
still work without prompts, which is what you want in a script. Without
a terminal, a missing argument fails and prints a full example.

```
make key-create NAME=bob TTL=7d TOKENS=1000000
make key-create NAME=bob TTL=forever TOKENS=unlimited
make key-create NAME=bob TTL=12h TOKENS=500k MODELS=mrfusion-docker-nvidia-llama/qwen4-35b-a3b-abliterated-q8_0
make key-list
make key-info NAME=bob
make key-extend NAME=bob TTL=7d
make key-extend NAME=bob TTL=forever
make key-topup NAME=bob TOKENS=100000
make key-topup NAME=bob TOKENS=unlimited
YES=true make key-revoke NAME=bob
```

`make key-create` asks for the name, then a lifetime (`1h`, `12h`,
`1d`, `7d`, `30d`, `forever`, or a custom value such as `30m` or `4w`;
the default is `7d`), then the token budget (`1000000`, `500k`, `1M`,
`unlimited`, or a custom value; the default is `1000000`), then the
models. The model list is every routable name (`<host>-llama/<id>`,
`<host>-vllm/<id>`), plus `all`, which is the default.
It prints a summary, creates the key, and prints the key once. The
curl example uses the first model this key may call, or the first
discovered model when the key allows every model, and the models that
key can use are listed under it.

`TTL` is added to the current time. The maximum is 365 days.
`TTL=forever` (any capitalization) omits `expires_at`, so the key never
expires. `TTL=never` is an alias for the same value. `TOKENS` is the
key's token budget for its life, counting prompt and completion
tokens. `TOKENS=unlimited` omits `rate_limit`, so the key has no token
cap. `MODELS` is an optional comma-separated allowlist.

`make key-list` prints a table: name, id, expiry (relative and
absolute, or `never`), tokens used and budget (or `unlimited`),
models, and status (`active`, `expired`, or `exhausted`). A permanent
key is not marked expired. An unlimited key is not marked exhausted.

`make key-info`, `make key-extend`, `make key-topup`, and
`make key-revoke` ask you to choose a key when `NAME` is missing. The
choice shows the name, expiry, and tokens used. Extend and topup then
ask for the new lifetime or the tokens to add. Revoke asks you to
confirm, and the default is no, unless you set `YES=true`.

`make key-extend NAME=bob TTL=forever` clears the key's expiry.
`make key-extend NAME=bob TTL=7d` on a permanent key sets the expiry
to now plus 7 days. `make key-topup NAME=bob TOKENS=unlimited` removes
the token cap. Topup on a key that is already unlimited explains that
and does not change the key.

## Calling the API

Send the virtual key as a bearer token:

```
curl -sS "https://BIFROST_TRAEFIK_HOST/v1/chat/completions" \
  -H "Authorization: Bearer sk-bf-..." \
  -H "Content-Type: application/json" \
  -d '{"model":"mrfusion-docker-nvidia-llama/qwen4-35b-a3b-abliterated-q8_0","messages":[{"role":"user","content":"Hello"}]}'
```

`x-bf-vk: sk-bf-...` is also accepted. A key over its budget gets
`429`. A key past its expiry gets `403`.

Usage is counted after each request finishes, so several requests in
flight can pass the cap. Leave headroom, and have clients send
`max_tokens`. A crash can drop usage that has not been written yet.

## Admin login

Bifrost has its own admin account. The username and password are in
the env file. You use them to sign in to the admin UI.

Sentry auth is optional and separate, and `make config` asks about it
only after you publish the admin UI. When `BIFROST_ADMIN_ENABLED=true`
and `BIFROST_OAUTH2=true` or `BIFROST_MTLS_AUTH=true`, Traefik requires
that check on the admin host only (OAuth2 forward-auth, plus
`BIFROST_OAUTH2_AUTHORIZED_GROUP` when you set a group, or mTLS). A
browser passes sentry auth first, then Bifrost's login. With the admin
UI off, those values are not applied: there is no admin router and no
forward-auth or mTLS middleware. The inference host does not use sentry
auth either way. Virtual keys remain the credential for `/v1`.

`make install`, `make provision`, and the `key-*` targets work with
the admin UI off. They talk to Bifrost inside the container. The admin
UI, `/api`, `/ws`, and `/metrics` are not routed on the inference host.
