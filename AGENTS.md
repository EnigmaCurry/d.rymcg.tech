# AGENTS.md

Guidance for an AI agent working with d.rymcg.tech on its own workstation.

d.rymcg.tech is a collection of Docker Compose projects plus a CLI.
You run it on the workstation. The server only runs containers, reached
through an SSH Docker context.

This is the self-managed workstation. The checkout and the `.env` files
stay on that machine. A server that keeps the checkout on the host is a
different flow: [DRTCTL_AGENT.md](DRTCTL_AGENT.md).

## Repository conventions

- Each top-level directory is a project (`traefik`, `whoami`,
  `forgejo`, ...). `d.rymcg.tech list` shows them all.
- `<project>/.env-dist` is the config template. Its comments document
  every variable. Read it before you configure a project.
- A configured instance is `<project>/.env_<CONTEXT>_<INSTANCE>`
  (`INSTANCE` is `default` unless `instance=` is given). With
  `DRT_ENV_DIR` set, that file is
  `$DRT_ENV_DIR/<project>/.env_<CONTEXT>_<INSTANCE>`.
- The root `.env_<CONTEXT>` holds context-wide settings such as
  `ROOT_DOMAIN`, `PUBLIC_HTTPS_PORT`, and `DEFAULT_TIMEZONE`. With
  `DRT_ENV_DIR` set, it is `$DRT_ENV_DIR/.env_<CONTEXT>`.
- `<project>/docker-compose.instance.yaml` is a ytt template. `make
  install` runs the project's `override-hook` and writes
  `docker-compose.override_<CONTEXT>_<INSTANCE>.yaml` (under
  `$DRT_ENV_DIR/<project>/` when `DRT_ENV_DIR` is set). Traefik labels,
  auth middleware, and optional features are mostly there.
- The `.env` files and `passwords.json` hold secrets. Never commit
  them and never print their values into chat (see
  [Safety rules](#safety-rules)).
- Per-project docs are in `<project>/README.md`. Link to or follow
  them. Don't restate them here.

`d.rymcg.tech make <project> <target>` runs a project's make target
from any directory. `d.rymcg.tech make - <target>` runs the root
Makefile. Inside a project directory, `make <target>` does the same
thing.

## Inspect before acting

Find out what already exists before asking the user or changing
anything:

```bash
docker context ls                          # contexts; * marks the current one
docker context show
d.rymcg.tech status                        # running projects on the current context
d.rymcg.tech make <project> status         # containers for one project
d.rymcg.tech make <project> dotenv_get var=VAR_NAME
d.rymcg.tech dotenv_get var=ROOT_DOMAIN    # root .env_<CONTEXT>
```

With `DRT_ENV_DIR` set, list configs with
`ls "$DRT_ENV_DIR/<project>/.env_"*`. Otherwise use `ls <project>/.env_*`.

If the context is reachable and Traefik is running, the server is
already set up. Go straight to the task.

## Setup interview

Run this interview **only** when [Inspect before acting](#inspect-before-acting)
finds no reachable Docker context with Traefik already running.
Otherwise skip the interview and go straight to the user's task.

Skip any question already answered by the user or already detected
from the environment (an existing Docker context, an existing root
`.env_<CONTEXT>`, a domain or host the user already named, and so
on).

Ask the remaining questions **verbatim in one batch**, with the
exact prompt wording and option labels below. Do not invent extra
questions or reword the prompts or choices. Follow-ups listed under
a choice are asked only when that choice is selected.

### 1. Server

Ask this question verbatim:

> Which server should we deploy to?

- `Any SSH host (existing server; I will install Docker if needed)`
  Follow-up only if chosen: SSH hostname or IP, and SSH user
  (default `root`). Then follow
  [SSH host and Docker context](#7-ssh-host-and-docker-context).
  If Docker is missing, follow [DOCKER.md](DOCKER.md)
  (`d install-docker`).
- `New DigitalOcean droplet (via d droplet quick)`
  Follow-up only if chosen: region and size, or use the defaults
  in [DIGITALOCEAN.md](DIGITALOCEAN.md). Confirm cost before
  creating. Wait for confirmation before
  `d droplet quick --yes` without `--dry-run`.

### 2. Root domain (`ROOT_DOMAIN`)

Ask this question verbatim:

> What domain or subdomain do you want to host apps under
> (for example `d.example.com`, so apps live at
> `<app>.d.example.com`)? You need DNS control for that name.

This sets `ROOT_DOMAIN` in the root `.env_<CONTEXT>` (and
`--domain` for `d droplet quick`).

### 3. Docker context name

Ask this question verbatim:

> What short Docker context name should I use for this server
> (not `default`; for example `prod` or the droplet name)?
> I can default to the short server or droplet name if you
> prefer.

### 4. TLS certificate method

Use these choices. They match [traefik/README.md](traefik/README.md).
With `d droplet quick`, map them to `--tls` as noted
([DIGITALOCEAN.md](DIGITALOCEAN.md)).

Ask this question verbatim:

> Which TLS certificate method should Traefik use?

- `Acme.sh + ACME-DNS` (recommended; wildcard certs via CNAME
  delegation, no root DNS API key) (`--tls acmedns`)
- `Traefik builtin ACME (TLS-ALPN-01)` (public server on port 443,
  no DNS delegation) (`--tls tls`)
- `Traefik builtin ACME (DNS-01)` (wildcard certs using DNS
  provider API credentials) (`--tls dns` on DigitalOcean)
- `Other / decide later` (for example Step-CA or Certificate
  Manager) (`--tls none` on `d droplet quick`)

### 5. Starter apps

Ask this question verbatim:

> Which apps should we deploy first?

- `Traefik + whoami smoke test only` (recommended first step)
- `Traefik + whoami + specific apps` (ask which apps)

### 6. User's Bash setup

Optional. Include this question only if the user will run the CLI
from their own terminal, consistent with
[Optional. The user's Bash](#optional-the-users-bash). Never edit
`~/.bashrc` without asking.

Ask this question verbatim:

> Should I add PATH, the `d` alias, and bash completion to your `~/.bashrc`?

- `Yes, add PATH, d alias, and bash completion to ~/.bashrc`
- `No, leave ~/.bashrc untouched`

After the answers, continue with [Workstation setup](#workstation-setup)
using those values. Do not re-ask a question this interview already
settled.

## Safety rules

- **Never print passwords, tokens, API keys, or other secret values
  into chat** — even after installing a service or when sharing
  login details. Point the user to the existing file path (such as
  `.env_<CONTEXT>_<INSTANCE>` or `passwords.json`), give a
  `dotenv_get` command they can run themselves, or write/surface the
  file via a file-viewer tool if the agent's harness provides one
  (outside the git checkout, never committed).
- **Never overwrite an existing instance config.** `config-dist`
  copies `.env-dist` over the instance file without asking. Check
  whether that file exists first. If it does, change it with
  `reconfigure`, or ask the user.
- **Ask before anything destructive or disruptive:** `destroy`
  (removes volumes), `uninstall`, `reinstall` of a service other people
  depend on, deleting contexts, or changing an existing instance's
  routing, TLS, or auth settings.
- **Things only the user can do:** DNS records, putting an SSH public
  key on the server, web-UI setup wizards, and creating OAuth2 apps at
  an identity provider. Show the exact values to enter and wait for
  confirmation.
- **Don't guess domains or IPs.** Read them from the existing config
  or ask.
- Instances with `<PREFIX>_INSTANCE_PROTECTION=true` refuse
  `uninstall` and `destroy`. Don't turn that off to get around it.

## Configuring and installing a service

`make config` is an interactive wizard. Use the non-interactive
targets:

```bash
d.rymcg.tech make <project> config-dist                    # only if no instance env file exists
d.rymcg.tech make <project> reconfigure var=VAR_NAME=value # one variable per call
d.rymcg.tech make <project> install
```

- `reconfigure` changes one existing variable and errors if the name
  isn't in the file. It doesn't touch anything else.
- `make config` also runs the project's `config-hook`, which may
  generate secrets or derived values, and some projects have other
  setup targets (for example `make traefik traefik-user`). Read the
  project's `Makefile` and README and do those steps yourself, or the
  install may be incomplete.
- Optional components are compose profiles, set by
  `<PREFIX>_DOCKER_COMPOSE_PROFILES`. Change it with `reconfigure`.
- Use `install` to apply config changes. It recreates changed
  containers and writes the compose override. Use `reinstall` when you
  need a clean teardown first, for example after changing profiles.
- Add `instance=<name>` to any target to work on a non-default
  instance.

Other per-project targets:

```bash
d.rymcg.tech make <project> logs-out [service=<name>]  # non-interactive logs
d.rymcg.tech make <project> restart service=<name>
d.rymcg.tech make <project> config-render             # render the full compose config
d.rymcg.tech make <project> uninstall                  # remove containers, keep volumes
d.rymcg.tech make <project> destroy                    # remove containers AND volumes
```

## Verifying

- `status` and `logs-out` for the containers.
- Test the HTTPS route from the workstation. Read `PUBLIC_HTTPS_PORT`
  first, since it isn't always 443:

  ```bash
  PORT=$(d.rymcg.tech dotenv_get var=PUBLIC_HTTPS_PORT)
  curl -sSI "https://whoami.example.com:${PORT}"
  ```

  A Traefik default certificate or a 404 means the router didn't
  match. A 401 or a redirect to the login page is expected for
  services behind auth.

## Changing a project (contributors)

1. Edit `.env-dist`, `docker-compose.yaml`,
   `docker-compose.instance.yaml`, and the project `Makefile` together.
   A new variable usually needs all of them (the `override-hook` passes
   it to ytt). Document the variable in `.env-dist`.
   Every service sets `TZ=${DEFAULT_TIMEZONE:-Etc/UTC}` (the root
   `DEFAULT_TIMEZONE`, exported by `make`), except database and cache
   sidecars, which stay on UTC. A project that needs its own override
   uses `TZ=${<PREFIX>_TIMEZONE:-${DEFAULT_TIMEZONE:-Etc/UTC}}` with a
   blank `<PREFIX>_TIMEZONE=` in `.env-dist`. If the image has no tzdata
   (the e2e `app:timezone` check reports `+0000`), also mount
   `${HOST_ZONEINFO:-/usr/share/zoneinfo}:/usr/share/zoneinfo:ro`
   (`HOST_ZONEINFO` is set per context; NixOS hosts use `/etc/zoneinfo`).
2. Render the config for each option combination you touched (auth on
   and off, each profile, and so on). Use `reconfigure` to flip options
   and `config-render` to check the result:

   ```bash
   d.rymcg.tech make <project> reconfigure var=WHOAMI_OAUTH2=true
   d.rymcg.tech make <project> config-render
   ```

3. Install on a test context or instance (not a production one unless
   the user says so), then verify as above.
4. `_e2e/` has an end-to-end test that builds a server from nothing on
   DigitalOcean. See [_e2e/README.md](_e2e/README.md). It costs money
   and creates DNS records, so only run it when asked.

## Workstation setup

Do these in order on the machine that will run `make`. Stop at the
first failure. `<repo>` is the checkout. Export `DRT_ENV_DIR` in the
same shell for every later `make` and `d.rymcg.tech` command, and put
that export in the shell rc so it survives a new terminal.

### 1. Workstation packages

Check, from the checkout:

```bash
make -C <repo> check-deps
```

Success: exit 0, and each line says `found`.

If it fails, install the packages in
[WORKSTATION_LINUX.md](WORKSTATION_LINUX.md) (or
[WORKSTATION_WSL.md](WORKSTATION_WSL.md) on WSL) and run `check-deps`
again. Those guides also install `keychain`, `sshfs`, WireGuard tools,
`w3m`, and `age`, which `check-deps` does not list. On a rootless
Linux or container workstation, install user-local binaries into
`~/.local/bin` as described in
[WORKSTATION_LINUX.md](WORKSTATION_LINUX.md).

### 2. Clone

```bash
git clone https://github.com/EnigmaCurry/d.rymcg.tech.git <repo>
```

Any directory is fine. The CLI finds the checkout from its own path.

Success: `<repo>/Makefile`, `<repo>/_scripts`, and `<repo>/traefik` exist.

### 3. `d.rymcg.tech` on `PATH`

```bash
export PATH="<repo>/_scripts/user:${PATH}"
command -v d.rymcg.tech
```

Success: `command -v` prints `<repo>/_scripts/user/d.rymcg.tech`.

That export is for this shell. The optional step below is for the
user's own terminal.

### Optional. The user's Bash

Do this only when the user will run the CLI from their own terminal.
Ask before you change `~/.bashrc`. Append a line only when `grep -F`
shows it is not already there. Close the terminal and open a new one;
[WORKSTATION_LINUX.md](WORKSTATION_LINUX.md) says the block takes
effect then.

These are the lines [WORKSTATION_LINUX.md](WORKSTATION_LINUX.md) puts
in `~/.bashrc`. Use the real checkout path in place of the path in
that guide:

```bash
export PATH=${PATH}:<repo>/_scripts/user
eval "$(d.rymcg.tech completion bash)"
__d.rymcg.tech_cli_alias d
```

`__d.rymcg.tech_cli_alias d` is the `d` alias. The `eval` line loads
tab completion for `d.rymcg.tech` and for that alias.

If this setup uses `DRT_ENV_DIR`, put the same `export DRT_ENV_DIR=...`
in `~/.bashrc`. `make` reads that variable from the environment, so a
new shell that does not export it uses the files inside the clone.

`docker context use` is stored by Docker, so a new shell keeps the
current context. For an alias that always targets one context,
`d.rymcg.tech aliases` prints a
`__d.rymcg.tech_context_alias <name>` line. Add one only if the user
wants it.

### 4. script-wizard

```bash
test -x <repo>/_scripts/script-wizard && echo installed
```

Success: it prints `installed`.

If not:

```bash
d.rymcg.tech script install_script-wizard --yes
```

That downloads the version pinned in `.tools.lock.json`. Success is
exit 0 and the same `test -x` afterwards.

### 5. `DRT_ENV_DIR`

Keep every generated env file outside the clone:

```bash
export DRT_ENV_DIR="${HOME}/.local/share/d.rymcg.tech/env"
mkdir -p "${DRT_ENV_DIR}"
```

`DRT_ENV_DIR` is an ordinary environment variable.
`_scripts/Makefile.globals` reads it. The directory can be anywhere
outside the checkout. `mkdir` is required: root `config-dist` does not
create it.

| What | With `DRT_ENV_DIR` | Without it |
| --- | --- | --- |
| Root context config | `$DRT_ENV_DIR/.env_<CONTEXT>` | `<repo>/.env_<CONTEXT>` |
| Project instance config | `$DRT_ENV_DIR/<project>/.env_<CONTEXT>_<INSTANCE>` | `<project>/.env_<CONTEXT>_<INSTANCE>` |
| Compose override | `$DRT_ENV_DIR/<project>/docker-compose.override_<CONTEXT>_<INSTANCE>.yaml` | `<project>/docker-compose.override_<CONTEXT>_<INSTANCE>.yaml` |
| Saved passwords | `$DRT_ENV_DIR/<project>/passwords.json` | `<project>/passwords.json` |

`<CONTEXT>` is the name `docker context show` prints. `<INSTANCE>` is
`default` unless you pass `instance=`. `make install` writes the
override (it passes `instance=` through). A bare `make override`
without `instance=` writes a file whose name omits `_default`, and
compose will not pick that file up.

Project Makefiles `include` the root env file and stop if it is
missing. Create the root file (step 8) before any project target.
Project `config-dist` creates `$DRT_ENV_DIR/<project>/` itself.

### 6. SSH key

Check:

```bash
test -f "${HOME}/.ssh/id_ed25519.pub" && echo key
```

Success: it prints `key`. If not, create one the way
[WORKSTATION_LINUX.md](WORKSTATION_LINUX.md) does:

```bash
ssh-keygen -t ed25519 -f "${HOME}/.ssh/id_ed25519"
```

Load it for this shell, as that guide does:

```bash
eval "$(keychain --quiet --eval --agents ssh id_ed25519)"
```

If `keychain` is not installed (minimal or container environments),
start a plain agent instead:

```bash
eval "$(ssh-agent -s)"
ssh-add "${HOME}/.ssh/id_ed25519"
```

Success: `ssh-add -L` prints a public key. The server account has to
authorize that public key. That is the user's step unless they are
using `d droplet quick`, which installs a key itself
([DIGITALOCEAN.md](DIGITALOCEAN.md)).

### DigitalOcean droplet (`d droplet quick`)

`d.rymcg.tech --help` and `d.rymcg.tech droplet help` print usage.
`d droplet quick` is the interactive wizard. For an unattended run,
pass `--yes` (or `--non-interactive`) plus `--name` and `--domain`.
Flags override `GUMDROP_QUICK_*` environment variables. `--dry-run`
prints the resolved options and exits without creating resources.

```bash
d.rymcg.tech droplet quick --help
d.rymcg.tech droplet quick --yes --dry-run \
  --name <name> --domain <domain> \
  --region nyc2 --size s5-2vcpu-2gb \
  --tls acmedns --whoami yes
```

`--size` takes any slug DigitalOcean currently offers in that region
(`s-2vcpu-4gb`, `s5-2vcpu-2gb`, `s5-2vcpu-2gb-30gb`, and so on).
Read the live catalog with `doctl compute size list` when a slug is
rejected. Without a TTY, interactive prompts fail with a stderr
message; pass `--yes` for an unattended run. Full flag list:
[DIGITALOCEAN.md](DIGITALOCEAN.md).

Creating a droplet costs money. Wait for the user's confirmation
before running `d droplet quick --yes` without `--dry-run`.

### 7. SSH host and Docker context

`d.rymcg.tech new-context` is interactive. Don't drive it. It writes
this SSH config and then runs the `docker context` commands below.
`<name>` is the short context name (not `default`). `<host>` is the
server's DNS name or IP. The wizard sets `User root`; if the Docker
account is not root, use that account instead.

```
Host <name>
     Hostname <host>
     User root
     ControlMaster auto
     ControlPersist yes
     ControlPath /tmp/ssh-%u-%r@%h:%p
```

Check the host block:

```bash
grep -q "^Host <name>$" "${HOME}/.ssh/config" && echo ssh-host
```

Success: it prints `ssh-host`.

Create and select the context with the same commands the wizard runs:

```bash
docker context create <name> --description "Created by 'd.rymcg.tech context new'" --docker "host=ssh://<name>"
docker context use <name>
docker context show
```

Success: `docker context show` prints `<name>`, not `default`.

`d.rymcg.tech context use <name>` does the same `docker context use`.
`d.rymcg.tech context` with no arguments is the interactive picker.

Reachability:

```bash
make -C <repo> check-docker
```

Success: `Docker is running.`

If this fails, the SSH login or the remote daemon is the problem.
`d.rymcg.tech install-docker` is interactive. Follow
[DOCKER.md](DOCKER.md) with the user when the server does not have
Docker yet.

### 8. Root `.env_<CONTEXT>`

`<context>` below is `docker context show`.

```bash
test -f "${DRT_ENV_DIR}/.env_<context>" && echo root-env
```

If it is missing:

```bash
d.rymcg.tech make - config-dist
d.rymcg.tech make - reconfigure var=ROOT_DOMAIN=<domain>
```

Use the domain the user gave you. `config-dist` overwrites, so only
run it when the file is absent. `reconfigure` only changes a variable
that is already in the file. Read `.env-dist` for the other root
settings (`DEFAULT_TIMEZONE`, `PUBLIC_HTTPS_PORT`, proxy protocol,
cleartext passwords). Set one variable per `reconfigure` call when the
default is wrong.

Success:

```bash
d.rymcg.tech dotenv_get var=ROOT_DOMAIN
```

prints the real domain, not `d.example.com`.

### 9. Traefik, then whoami

Read [traefik/README.md](traefik/README.md) and `traefik/.env-dist`
before choosing a TLS method. Certificate settings come from those
files.

```bash
test -f "${DRT_ENV_DIR}/traefik/.env_<context>_default" || d.rymcg.tech make traefik config-dist
d.rymcg.tech make traefik config-domain
d.rymcg.tech make traefik traefik-user
```

`config-domain` sets `TRAEFIK_ROOT_DOMAIN` from `ROOT_DOMAIN`.
`traefik-user` creates the `traefik` user on the server over SSH and
writes `TRAEFIK_UID`, `TRAEFIK_GID`, and `TRAEFIK_DOCKER_GID`. When
stdin is not a terminal it creates the user without a prompt. Then set
whatever else `traefik/.env-dist` and the README require for the TLS
method you and the user chose, with `reconfigure`, and install:

```bash
d.rymcg.tech make traefik install
```

Check:

```bash
docker ps --filter name=traefik-traefik --format '{{.Status}}'
```

Success: a status that starts with `Up`. The `traefik` service has no
healthcheck, so the status will not say `healthy`.

Then whoami. `config-dist` leaves HTTP auth empty, which turns basic
auth off. Set the hostname from `ROOT_DOMAIN`.

```bash
test -f "${DRT_ENV_DIR}/whoami/.env_<context>_default" || d.rymcg.tech make whoami config-dist
d.rymcg.tech make whoami reconfigure var=WHOAMI_TRAEFIK_HOST=whoami.<ROOT_DOMAIN>
d.rymcg.tech make whoami reconfigure var=WHOAMI_INSTANCE=default
d.rymcg.tech make whoami install
```

Check TLS from the workstation with the `curl` command under
[Verifying](#verifying). With auth left off, success is an HTTP
response from whoami. A certificate for the hostname needs the TLS
method from the Traefik README and DNS records the user creates.
Until DNS exists, a name that does not resolve is not a Traefik
failure.

Self-hosted acme-dns is only for the TLS method that uses it. Follow
[acme-dns/README.md](acme-dns/README.md) with `config-dist`,
`reconfigure`, and `install`. [traefik/README.md](traefik/README.md)
says a self-hosted acme-dns used by acme.sh belongs on a different
machine. On the host where it runs:

```bash
docker ps --filter name=acme-dns-acmedns --format '{{.Status}}'
```

Success: a status that starts with `Up`. That service has no
healthcheck either.

## Further documentation

- [README.md](README.md): project overview and service list
- [WORKSTATION_LINUX.md](WORKSTATION_LINUX.md), [WORKSTATION_WSL.md](WORKSTATION_WSL.md): workstation setup
- [DOCKER.md](DOCKER.md): Docker server setup
- [TOUR.md](TOUR.md): guided first install
- [traefik/README.md](traefik/README.md), [acme-dns/README.md](acme-dns/README.md),
  [forgejo/README.md](forgejo/README.md), [oauth2-proxy/README.md](oauth2-proxy/README.md)
- [_scripts/drtctl/README.md](_scripts/drtctl/README.md): non-interactive helper for a server that keeps the repo and `.env` files on the host. DigitalOcean is the first provider. Assistant instructions: [DRTCTL_AGENT.md](DRTCTL_AGENT.md).
