# llama.cpp

[llama.cpp](https://github.com/ggml-org/llama.cpp) is a high-performance
LLM inference engine written in C/C++. This service runs the
`llama-server` which provides an OpenAI-compatible API for serving
GGUF models.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Config

```
make config
```

This will ask you to enter the domain name to use, select the GPU
profile (cpu/cuda/rocm), choose the image variant (server/full/light),
pin to an image tag (optional), and configure model storage. It
automatically saves your responses into the configuration file
`.env_{DOCKER_CONTEXT}_{INSTANCE}`.

### Image Variants

- **server** - Only `llama-server` (smallest, recommended for API-only use)
- **full** - `llama-server` + model conversion tools + quantization tools
- **light** - `llama-server` + `llama-cli` (minimal)

Set `LLAMA_IMAGE_TAG` to pin the image to a specific release (e.g.,
`server-rocm-v0.1.2`); leave blank for the latest (rolling) image.

### Authentication and Authorization

`LLAMA_API_TOKEN` is required. llama-server reads it as `LLAMA_API_KEY`
and checks `Authorization: Bearer <token>` on API requests, including
from the Docker network. Traefik does not check this token. The public
route still uses the IP allowlist, and HTTP basic auth, OAuth2, or
mTLS when you turn those on.

`make config` generates a token when `LLAMA_API_TOKEN` is empty and
keeps one that is already set. `make install` stops until it is set.
An existing install with a blank token stops on the next `make
install`. Run `make config`, or `make reconfigure
var=LLAMA_API_TOKEN=...`, then `make install` again.

See [AUTH.md](../AUTH.md) for information on adding external
authentication on top of your app.

### Gateway lockdown

`LLAMA_PUBLIC_ROUTE` defaults to `true`. Blank counts as true and keeps
the Traefik routers, including the web UI. `false`, `0`, or `no`
removes every Traefik label. The API token is required either way.
The container stays on its compose network, and on
`LLAMA_BACKEND_NETWORK` when that is set.

`LLAMA_BACKEND_NETWORK` joins an extra Docker network. `make install`
creates it when the name is set. `LLAMA_BACKEND_ALIAS` (default
`llama`) is the DNS name on that network, and only there. Point
[Bifrost](../bifrost#readme) at `http://llama:8080`. `make config`
in bifrost copies `LLAMA_API_TOKEN` into that backend's record.

## Install

```
make install
```

## Using llama.cpp

llama.cpp server provides an OpenAI-compatible REST API and includes a
built-in web UI for model selection and chat. Access the web UI at
`https://{LLAMA_TRAEFIK_HOST}`.

The page loads without the API token. Chat does not. When the UI
reports that the API key is missing or invalid, open Settings, then
General, and paste `LLAMA_API_TOKEN` into API Key. The browser stores
it and sends `Authorization: Bearer` on later requests. `GET /health`
does not require the token. This service has no container health
check, so `make wait` only checks that the container stays running.

The model id is the alias, not the GGUF path. Leave
`LLAMA_MODEL_ALIAS` blank and the server uses the filename in
lowercase without `.gguf`
(`Qwen4-35B-A3B-Abliterated-Q8_0.gguf` becomes
`qwen4-35b-a3b-abliterated-q8_0`) when only one GGUF is on disk, or
when `LLAMA_INITIAL_MODEL` points at one file. Set
`LLAMA_MODEL_ALIAS` to choose the name yourself. Bifrost then lists
it as `<host>-llama/<alias>`. After you change the alias, run
`make install` so llama-server starts with it.

### API Documentation

- [llama.cpp server API](https://github.com/ggml-org/llama.cpp/blob/master/docs/server/README.md)
- [OpenAI-compatible API](https://github.com/ggml-org/llama.cpp/blob/master/docs/server/usage.md)

### Tool Calling and Web Search

Function/tool calling is enabled by default via the `--jinja` flag
(`LLAMA_JINJA=true`). This allows consuming services like Open WebUI
to use tool calling for features like web search, code execution, and
more.

Note that llama.cpp only **generates tool call requests** — it does not
execute tools itself. The consuming service (e.g., Open WebUI, Cursor,
or any external coding agent) must handle tool execution and return
results to the model.

#### Built-in Tools

llama.cpp also supports **built-in tools** that run inside the container
itself (via the `--tools` flag, controlled by `LLAMA_TOOLS`). These allow
llama.cpp's own web UI to act as a standalone assistant that can read/write
files and execute shell commands **inside the container**.

Available built-in tools: `read_file`, `write_file`, `edit_file`,
`apply_diff`, `exec_shell_command`, `file_glob_search`, `grep_search`.

**Built-in tools are disabled by default** (`LLAMA_TOOLS=`) because they
only have access to files inside the container (e.g., `/models/`). They
are not useful for external coding agents, which use the OpenAI-compatible
tool calling API instead — the agent executes tools on the host, and
llama.cpp only generates the tool call requests.

To enable built-in tools, set `LLAMA_TOOLS=all` in your `.env` file and
run `make reinstall`.

### Idle Model Unloading

llama.cpp can automatically unload models from GPU/RAM after a period of
inactivity to conserve resources. Any new request will automatically
trigger a reload.

```
LLAMA_SLEEP_IDLE_SECONDS=300
```

Set the number of seconds of idleness before the server enters sleep mode.
Leave blank to disable (models stay loaded until evicted by LRU).

### Model Management

Models are stored in the `/models` directory inside the container,
which is backed by either a Docker volume or a host path (configured
via `LLAMA_MODELS_HOST_PATH`).

The server runs in **router mode** with `--models-dir /models`, which
auto-discovers `.gguf` files both at the root of `/models` and in
per-model subdirectories. Models are evicted using LRU when
`LLAMA_MODELS_MAX` is reached.

**Important:** The model file changes (adding or deleting `.gguf` files)
are **not automatically detected** by llama.cpp at runtime. After adding
or removing models, you must restart the service for llama.cpp to
recognize the changes:

```
make restart
```

A [model reload endpoint](https://github.com/ggml-org/llama.cpp/issues/21779)
is being developed upstream that will allow llama.cpp to rescan its models
directory without a restart. Once available, this will be integrated into
the model management targets.

The model tools operate on `/models` directly, so they work even when the
service is stopped or will not start. In that case a temporary container is
started from the service definition for the duration of the command (one
container per command, removed afterwards). Use `--yes` with
`make delete-models ARGS=--yes` (or any of the tools) in scripts: without a
terminal, the tools refuse to confirm destructive actions unless `--yes` is
given.

#### Adding Models

```
make add-models
```

Prompts you for model sources. Supports:
- **HF identifier alone**: `user/repo` — shows a menu of the repository's
  model directories and loose `.gguf` files
- **HF identifier with directory**: `user/repo:UD-Q4_K_XL` — downloads that
  model directory directly, all shards included
- **HF identifier with file**: `user/repo:path/to/file.gguf`
- **Direct URLs**: `https://huggingface.co/user/repo/resolve/main/model.gguf`

A model directory (as used by unsloth and most current GGUF repos, where
each quant lives in its own folder) is downloaded as one unit into
`/models/<model>-<quant>/`, so every shard of a split GGUF stays together.
The repository's model name prefixes the quant folder name, because the
folder alone (`UD-Q4_K_XL`, `Q4_K_M`) is not a usable model name:
`unsloth/Qwen4-35B-A3B-GGUF` + `UD-Q4_K_XL` becomes
`/models/Qwen4-35B-A3B-UD-Q4_K_XL/`. You are shown that name and can change
it before the download starts.

For multimodal models, the repository's vision projector (`mmproj-*.gguf`)
is offered after the model finishes and is placed in the same directory;
llama.cpp pairs them automatically. If the projector already exists anywhere
in `/models` (at the root or inside another model folder), it is hardlinked
into the model directory instead of downloaded or stored again; the link
falls back to a copy only if hardlinks are not possible.

Repositories that keep their files at the top level work too. A loose
`.gguf` model gets its own directory, and if it is split, every shard is
fetched into it. Companion files that are not models on their own are put
with the model they belong to: draft models (`mtp-*`, `dspark-*`,
`dflash-*`) go inside the model directory, and LoRA adapters go in an
`adapters/` subfolder, which llama.cpp's model scan ignores. The command
prints the matching `lora =` or `spec-draft-model =` line to add to
`models.ini`.

Direct URLs are saved as plain files at the root of `/models/`, where
llama.cpp treats every `.gguf` as a model. Use the repository form for
split models and companion files.

Interrupted downloads resume where they left off; a file that is already
complete is skipped, and if a partial file is found you are offered resume,
re-download, or skip. Before a download starts, the free space in `/models`
is checked against the remote size and the download is refused if it will not
fit. Stopping `make add-models` (Ctrl-C) also stops the
download inside the container, and a download left over from a hard-killed
run is stopped before a new one starts for the same file.

For gated/private models, set `LLAMA_HF_TOKEN` in your `.env` file. It is
read from the environment and handed to `curl` through its config stream,
so it is not part of any command line, and it is only sent to
`huggingface.co` (never to a direct URL on another host).

After downloading, run `make restart` to make the new model available
in llama.cpp.

#### Organizing Existing Models

```
make organize-models
```

Models downloaded before the per-directory layout (plain `.gguf` files at
the root of `/models/`) can be moved into place in one step. The target
prints a plan first, then:

- moves each model (and all its shards) into `/models/<model>/`
- moves sidecar metadata files along with the model
- moves each matching `mmproj-*.gguf` into the model directory, linking it
  into any other model directory that needs it (a projector can serve
  several variants, e.g. Q6_K and Q8_0)
- hardlinks a projector that already sits inside one model folder into the
  other folders that use it, so it is stored once
- puts loose LoRA adapters in `<model>/adapters/` and draft models inside
  the model directory, instead of giving them model folders of their own
- pairs a loose projector with an already-organized model folder when no
  flat model matches it
- rewrites the `model`, `mmproj`, `lora` and `spec-draft-model` paths in
  `models.ini`, and adds a `mmproj =` line to every section whose model folder
  now contains a projector (including the hardlinked copies), after saving a
  timestamped backup of it (only when the file actually changes; the preset
  must be enabled)

The files are moved before `models.ini` is rewritten. If that last step
fails, the files stay where they are, `models.ini` is left untouched, and
the command says so.

Already-organized models are left alone, so it is safe to run more than
once. Restart afterwards. Use `make organize-models ARGS=--dry-run` to see
the plan without changing anything.

#### Listing Models

```
make list-models
```

Lists the models in `/models/` with their model ID and total size. Split
GGUFs are listed once (shard sizes summed); projectors, LoRA adapters and
draft files are hidden, because they are not models on their own:

```
Qwen3.8-27B-UD-Q8_K_XL.gguf (Qwen3.8-27B-UD-Q8_K_XL) - 29.30 GB
Qwen4-35B-A3B-UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf (Qwen4-35B-A3B-UD-Q4_K_XL) - 33.75 GB
```

For JSON output of the same inventory (one object per model, with its shard
files and total size):

```
make list-models-json
```

`make list-models ARGS=--api` shows the raw JSON that llama.cpp itself
reports instead (requires the service to be running).

#### Deleting Models

```
make delete-models
```

Interactive multi-select menu to remove models from `/models/`. Deleting a
model removes all of its shards; when it was the last model in its folder,
the projector, adapters, loose companion files and the folder itself go too.
For scripts, skip the menu and name the models instead:

```
make delete-models ARGS="--yes --model Qwen4-35B-A3B-UD-Q4_K_XL"
```

`--model` matches the labels shown by `list-models` and can be repeated.
If several quants share one folder, the shared files are kept until the last
of them is deleted. Deleting a flat model also removes the loose companions
that are named after it; a loose projector is left alone because it may be
shared. Uppercase `.GGUF` files are shown with a note: llama.cpp's scan is
case-sensitive and ignores them, but the tools count them when deciding
whether a folder still holds models, so a shared projector is not removed by
mistake. If the models preset is enabled
(`LLAMA_MODELS_PRESET_ENABLED=true`), the matching `models.ini` section is
removed too, whether it is found by its `model` path or by its name. Any
remaining section that points at a file that no longer exists is reported.

After deleting a model that was currently loaded, run `make restart`
to update llama.cpp.

#### Manual Model Placement

You can also place `.gguf` files directly:
- **Host path**: Copy files to the path configured in `LLAMA_MODELS_HOST_PATH`
- **Docker volume**: Use `make shell` and download via `curl` inside the container

llama.cpp's `--models-dir` scanner treats every immediate subdirectory of
`/models/` as one model, so keep a split GGUF and its projector together in
a single subdirectory:

```
/models/
├── Qwen3.8-27B-UD-Q8_K_XL.gguf          # single file, flat
└── Qwen4-35B-A3B-UD-Q4_K_XL/            # split + multimodal
    ├── Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf
    ├── Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf
    └── mmproj-F16.gguf                  # name must start with "mmproj"
```

#### Per-Model INI Configuration

All model configurations are stored in a single `/models/models.ini`
file that the server reads at startup. Each section in the INI file
are custom configs for a model that exists in `/models/` as a .gguf file.

Example `models.ini`:

```ini
[llama3]
model = /models/llama-3-8b-instruct.Q5_K_M.gguf
ctx-size = 8192
ngl = 35
threads = 8

[mistral]
model = /models/mistral-7b-instruct-v0.3.Q4_K_M.gguf
ctx-size = 4096
ngl = 20
threads = 8

[qwen]
model = /models/qwen2.5-coder-7b-instruct.Q5_K_M.gguf
ctx-size = 16384
ngl = 35
threads = 8

[qwen4-vl]
model = /models/Qwen4-35B-A3B-UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf
mmproj = /models/Qwen4-35B-A3B-UD-Q4_K_XL/mmproj-F16.gguf
ctx-size = 262144
ngl = 99
```

##### Key config parameters

| Parameter  | What it controls |
|------------|------------------|
| `model`    | Absolute path to the GGUF file |
| `ctx-size` | Context window size in tokens. Larger values use more VRAM. |
| `ngl`      | Number of GPU layers offloaded. Set to `0` for CPU-only; increase until you hit VRAM limits. |
| `threads`  | CPU threads for the layers that remain on CPU. |
| `cache-type-k` / `cache-type-v` | KV cache data type. `q8_0` halves KV cache memory at a negligible quality cost. |
| `mmproj`   | Path to a vision projector, for multimodal models. |

**Two things that surprise people:**

1. **`LLAMA_CONTEXT_LENGTH` in `.env` overrides `ctx-size` in `models.ini`.**
   It is not a fallback. llama-server merges the global `--ctx-size` into
   every model preset, so a global value wins over the per-model value.
   Leave `LLAMA_CONTEXT_LENGTH` blank if you want `models.ini` to control
   context sizes. If it is blank and a model has no section here, that
   model loads at its **native** maximum, which is often too large to fit
   in VRAM (e.g. 262144, or 1048576 for some models).
2. **`ctx-size` is a total, not per-request, when slots are involved.**
   llama.cpp only keeps the unified KV pool (one shared context that any
   request can use in full) when the slot count is auto-detected. If you
   set `LLAMA_PARALLEL`, the template also passes `--kv-unified`; without
   it llama.cpp divides `ctx-size` between the slots (4 slots with
   `ctx-size = 131072` gives each request only 32768 tokens).

##### Managing Model Configurations

```
make manage-model-configs
```

This target opens an interactive editor workflow:

1. Downloads `models.ini` from the container if it exists, or creates a new file with commented-out example sections
2. Opens the file in your `$EDITOR` (falls back to `nano` if unset)
3. After you save and close the editor, validates INI syntax locally using Python's `configparser`
   - If syntax is invalid, the upload is skipped (container file untouched) and the file re-opens in the editor; press N during the 5-second countdown to abort entirely
   - If `python3` or `configparser` are not available locally, a warning is shown and you're asked whether to proceed with the upload anyway
4. If valid (or you chose to proceed without validation), uploads to the container
5. Reminds you to restart the service

##### Manual Configuration

You can also edit `models.ini` directly in the `/models/` directory
(on the host or inside the container). After adding or updating the
INI file, restart the service:

```
make restart
```

**Important:** llama.cpp reads the preset file at startup only — it
does not hot-reload it. Changes require a restart to take effect.

##### Disabling the preset file

Set `LLAMA_MODELS_PRESET_ENABLED=false` in your `.env` file to disable
the `--models-preset` flag. Models will still be auto-discovered via
`--models-dir`, but without per-model configuration.

### Shell Access

```
make shell
```

Enter the container shell to run `llama-cli`, `llama-quantize`, or
other tools (available depending on the image variant selected).

## Destroy

```
make destroy
```

This completely removes the container and deletes all its volumes.
