# Bifrost

[Bifrost](https://github.com/maximhq/bifrost) (Apache-2.0) is an LLM
gateway. This service puts it in front of [llama.cpp](../llama-cpp#readme)
and [vLLM](../vllm#readme) so you can hand out API keys that expire and
that stop working after a set number of tokens.

The image is the official `maximhq/bifrost` build, pinned to v2.9.0 by
digest. One container, no external database: configuration and request
logs are SQLite files on the `bifrost` volume, at `/app/data/config.db`
and `/app/data/logs.db`. A relative path such as `./config.db` is
resolved against the process working directory (`/app`), not `-app-dir`,
so the paths are absolute.

## Config

```
make config
```

This asks for the inference hostname and whether to publish the admin
UI. It then looks for llama.cpp and vLLM env files for the current
Docker context (`llama-cpp/.env_{DOCKER_CONTEXT}_*` and
`vllm/.env_{DOCKER_CONTEXT}_*`, or the same paths under `DRT_ENV_DIR`).
Only instances whose containers are actually running are offered.
`docker ps` (not `docker ps -a`) counts a container when its compose
project name is exactly `llama-cpp` or `llama-cpp_<instance>` (and the
same for `vllm`), or when the env-file label is the full path
`.../<project>/.env_<context>_<instance>` and `working_dir` or
`config_files` also points at that project directory. The env-file
basename is not enough: Bifrost's default env file has the same name
as vLLM's. Stopped configs are not listed; config prints how many were
skipped. If none are running, it says so and asks for the origin by
hand. Editor backups (a trailing `~`, `.bak`, `.orig`, `.swp`) are
ignored. Pick one running llama.cpp instance and one running vLLM
instance, or enter the origins by hand. The chosen API token is copied
into the Bifrost env file and is not printed. Only one instance of
each backend can be registered; Bifrost has a single URL for each.

If the chosen instance has `*_BACKEND_NETWORK` and `*_BACKEND_ALIAS`,
Bifrost uses `http://<alias>:<port>`. Otherwise, if its public route is
on, Bifrost uses `https://<traefik host>`. If the public route is off
and the instance is not on a shared network, `make config` offers to
write the network and alias (default network `llm-backends`) into that
instance's env file, and prints the `make install` command to apply
it. Declining prints the `reconfigure` commands instead and falls back
to the manual prompts.

It generates an admin username, a password, and a setup token in
`.env_{DOCKER_CONTEXT}_{INSTANCE}`. The password and the setup token
are not printed. Bifrost requires the password to be at least 12
characters and to include an uppercase letter, a lowercase letter, a
digit, and a special character.

`BIFROST_LOG_RETENTION_DAYS` is how many days Bifrost keeps request
logs (default 7, minimum 1). Bifrost v2.9.0 rejects `PUT /api/config`
when `log_retention_days` is missing or below 1, because an omitted
field is read as 0. `make provision` copies the current client config
from `GET /api/config` and sets this value, so fields such as
`allowed_origins` and `initial_pool_size` are not cleared. A blank
value in the env file means 7.

`make install` generates those secrets if they are still blank, creates
`BIFROST_BACKEND_NETWORK` when it is set, starts the container, and
runs `make provision`.

## Inference

Only `/v1` is routed on `BIFROST_TRAEFIK_HOST`:

```
Host(`BIFROST_TRAEFIK_HOST`) && PathPrefix(`/v1`)
```

`BIFROST_IP_SOURCERANGE` is the allowlist on that router only (default
`0.0.0.0/0`). It is not applied to the admin host. The virtual key is
the credential. Send it as
`Authorization: Bearer sk-bf-...` or `x-bf-vk`. Admin paths are not on
this host: `/`, `/api`, `/login`, `/ws`, `/metrics`, and `/health` do
not match the router, so Traefik does not forward them.

`make provision` turns on `enforce_auth_on_inference` and sets
`allow_direct_keys` to false. It also sets
`disable_auth_on_inference` on the dashboard login, so the dashboard
password is not required on `/v1` and a bearer virtual key is not
consumed as a dashboard login.

## Providers

`make provision` is idempotent. It creates the admin account on first
run (the setup token stays inside the container) and then configures
whichever backends have a URL:

* llama.cpp is a custom OpenAI provider named `llama`
  (`base_provider_type: openai`, `allow_private_network: true`).
  `BIFROST_LLAMA_URL` is the origin, for example `http://llama:8080`.
  Bifrost appends `/v1/chat/completions` itself; a trailing `/v1` is
  removed. When `BIFROST_LLAMA_API_TOKEN` is set it is stored with
  `POST /api/providers/llama/keys` (a create call does not keep
  `keys`). When it is blank the provider is keyless.
* vLLM is Bifrost's `vllm` provider. `BIFROST_VLLM_URL` is the origin,
  for example `http://vllm:8000`, and `BIFROST_VLLM_MODEL` is required.
  The token, when set, is stored on the provider key. The key's model
  list is `["*"]`.

`config.json` is rewritten on every start with only the SQLite paths.
Bifrost's default `source_of_truth` is `split`: on first boot those
paths are stored, and later starts keep database edits while the file
is unchanged. A missing `providers` section is left alone, so providers
and virtual keys created by the API survive a restart. v2.9.0 also
fixed a bug that dropped API-added keys when a provider hash changed
between starts. Change a URL or token with `reconfigure`, then
`make provision` again (or `make install`).

`GET /v1/models` can return an empty list for a virtual key on the
custom llama.cpp provider. Pass the model name llama.cpp is serving
(often `llama/<gguf name>`). For vLLM, use the name in
`BIFROST_VLLM_MODEL`.

## Shared network and lockdown

Set the same Docker network name on the backends and on Bifrost, for
example `llm-backends`:

```
LLAMA_BACKEND_NETWORK=llm-backends
LLAMA_BACKEND_ALIAS=llama
LLAMA_PUBLIC_ROUTE=false
LLAMA_API_TOKEN=...

VLLM_BACKEND_NETWORK=llm-backends
VLLM_BACKEND_ALIAS=vllm
VLLM_PUBLIC_ROUTE=false
VLLM_API_TOKEN=...

BIFROST_BACKEND_NETWORK=llm-backends
BIFROST_LLAMA_URL=http://llama:8080
BIFROST_LLAMA_API_TOKEN=...
BIFROST_VLLM_URL=http://vllm:8000
BIFROST_VLLM_MODEL=...
BIFROST_VLLM_API_TOKEN=...
```

`make config` copies each chosen backend token into the matching
`BIFROST_*_API_TOKEN` without printing it. `make provision` stores
that value on the provider key. A private backend rejects calls that
arrive without it.

`make install` creates the network if it does not exist. Each backend
stays on its compose network, so Traefik can still reach it while its
public route is on, and joins the external network under the alias.
`LLAMA_PUBLIC_ROUTE` and `VLLM_PUBLIC_ROUTE` default to `true` (blank
counts as true), which keeps today's routers. `false` drops that
app's Traefik router labels and requires its API token: `make config`
generates one, and `make install` or `make override` fails while the
token is empty. llama.cpp's web UI keeps its existing auth route
while the public route stays on.

vLLM used to check `VLLM_API_TOKEN` only with a Traefik
`Header(Authorization)` rule. When the token is set, the server is
now also started with `--api-key`, so a request that reaches vLLM
through the gateway still has to present it. llama.cpp already
enforces `LLAMA_API_TOKEN` in the process.

## Keys

Run these from the workstation. They call the admin API inside the
container. The admin password and setup token are not printed. The
virtual key value is printed once, by `key-create`.

```
make key-create NAME=bob TTL=7d TOKENS=1000000
make key-create NAME=bob TTL=12h TOKENS=50000 MODELS=llama/model.gguf
make key-list
make key-info NAME=bob
make key-extend NAME=bob TTL=7d
make key-topup NAME=bob TOKENS=100000
make key-revoke NAME=bob
```

`TTL` is one of `30m`, `12h`, `7d`, or `4w`. It is added to the current
time (or, for `key-extend`, to the later of now and the current
expiry). It is not aligned to a calendar. The maximum is 365 days.

The key's `rate_limit.token_max_limit` is `TOKENS`, and
`token_reset_duration` is `1Y`, with `calendar_aligned` false. That
makes the token count a lifetime cap for a key that does not outlive
the window. `key-extend` refuses an expiry more than 365 days after
the window started. `MODELS` is an optional comma-separated allowlist;
the default is `["*"]`, which is what a custom provider key needs.
`key-revoke` deletes the key.

Tokens are prompt plus completion. Bifrost adds
`stream_options.include_usage` on streams. A key over its cap gets
`429` and `token limit exceeded`. An expired key gets `403` and
`virtual key has expired`.

## Optional admin host

`BIFROST_ADMIN_ENABLED` defaults to `false`. Set it to `true` and set
`BIFROST_ADMIN_TRAEFIK_HOST` to publish a second router for the UI,
`/api`, `/ws`, and `/metrics`. That router is limited to OAuth2
forward-auth and an optional group, mTLS, and
`BIFROST_ADMIN_IP_SOURCERANGE`. That allowlist is its own Traefik
middleware. It does not apply to `/v1`, and `BIFROST_IP_SOURCERANGE`
does not apply here. The default is `0.0.0.0/0`, which allows any
source; narrow it (for example `192.168.1.0/24`) before you publish
the admin host. `make config` asks for the range when the admin host
is enabled. Keys are still issued with the make targets.

## Limits

Usage is counted after each request finishes. Several requests in
flight can pass the cap by about that many requests times each
request's size. Leave headroom, and have clients send `max_tokens`.

Usage is flushed to SQLite on an interval. A hard crash can lose the
counts that had not been flushed yet.

The cap is not a hard byte or token reservation. `429` means the
recorded total has reached `token_max_limit`. `403` means the key's
`expires_at` has passed.
