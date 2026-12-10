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
* Virtual keys with an expiry and a token budget. A key that has used
  its budget gets `429`. A key past its expiry gets `403`.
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

Discovery looks at llama.cpp and vLLM env files for this Docker
context and offers only instances whose containers are running. You
pick one llama.cpp instance and one vLLM instance. Bifrost has a
single URL for each. Stopped instances are counted, not listed. If
nothing is running, you enter the origin by hand.

A chosen instance that already has a backend network and alias is
reached at `http://<alias>:<port>` (`http://llama:8080`,
`http://vllm:8000`). If its public route is still on and it has no
shared network, Bifrost uses `https://<its traefik host>`. If the
public route is off and the instance is not on a shared network,
`make config` offers to set the network and alias (default network
`llm-backends`) in that instance's env file and prints the
`make install` command to apply it. The API token is copied into
`BIFROST_LLAMA_API_TOKEN` or `BIFROST_VLLM_API_TOKEN` and is not
printed. Both servers always require that token, including when the
public route is on. A blank token is not registered.

For a private backend, set the same network on the backend and on
Bifrost, turn its public route off, and keep its API token:

```
LLAMA_BACKEND_NETWORK=llm-backends
LLAMA_BACKEND_ALIAS=llama
LLAMA_PUBLIC_ROUTE=false

VLLM_BACKEND_NETWORK=llm-backends
VLLM_BACKEND_ALIAS=vllm
VLLM_PUBLIC_ROUTE=false

BIFROST_BACKEND_NETWORK=llm-backends
BIFROST_LLAMA_URL=http://llama:8080
BIFROST_VLLM_URL=http://vllm:8000
BIFROST_VLLM_MODEL=your-model
```

`BIFROST_VLLM_MODEL` is required when the vLLM URL is set. Use the
name vLLM is serving. Clients send that name to Bifrost as
`vllm/<id>`, and a llama.cpp model as `llama/<id>`. `make models`
prints the names.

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
backend URL, model, or token. It creates the Bifrost admin account on
first run and registers whichever backends have a URL.

## Keys

```
make models
make keys
```

`make models` asks each configured backend for `/v1/models` and prints
the names you send to Bifrost, prefixed with the provider (`llama/...`,
`vllm/...`).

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
make key-create NAME=bob TTL=12h TOKENS=500k MODELS=llama/model.gguf
make key-list
make key-info NAME=bob
make key-extend NAME=bob TTL=7d
make key-topup NAME=bob TOKENS=100000
YES=true make key-revoke NAME=bob
```

`make key-create` asks for the name, then a lifetime (`1h`, `12h`,
`1d`, `7d`, `30d`, or a custom value such as `30m` or `4w`; the
default is `7d`), then the token budget (default `1000000`; `500k` and
`1M` are accepted), then the models. The model list is every routable
name (`llama/<id>`, `vllm/<id>`), plus `all`, which is the default.
It prints a summary, creates the key, and prints the key once. The
curl example uses the first model this key may call, or the first
discovered model when the key allows every model, and the models that
key can use are listed under it.

`TTL` is added to the current time. The maximum is 365 days. `TOKENS`
is the key's token budget for its life, counting prompt and completion
tokens. `MODELS` is an optional comma-separated allowlist.

`make key-list` prints a table: name, id, expiry (relative and
absolute), tokens used and budget, models, and status (`active`,
`expired`, or `exhausted`).

`make key-info`, `make key-extend`, `make key-topup`, and
`make key-revoke` ask you to choose a key when `NAME` is missing. The
choice shows the name, expiry, and tokens used. Extend and topup then
ask for the new lifetime or the tokens to add. Revoke asks you to
confirm, and the default is no, unless you set `YES=true`.

## Calling the API

Send the virtual key as a bearer token:

```
curl -sS "https://BIFROST_TRAEFIK_HOST/v1/chat/completions" \
  -H "Authorization: Bearer sk-bf-..." \
  -H "Content-Type: application/json" \
  -d '{"model":"llama/model.gguf","messages":[{"role":"user","content":"Hello"}]}'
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
