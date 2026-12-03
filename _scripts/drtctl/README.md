# drtctl

Non-interactive helper for a [d.rymcg.tech](../../README.md) server.
DigitalOcean is the first provider. The core verbs (SSH, bootstrap,
apps, health, S3 export) are the same for a later provider.

The droplet is a self-contained **sworkstation**, the same model as
[`_e2e`](../../_e2e/README.md). The git checkout and every `.env` file live
on the droplet, under an unprivileged admin user. The machine you run
`drtctl` from holds an SSH key and a small non-secret inventory. It does
not hold the server's `.env` files.

This is separate from [gumdrop](../../DIGITALOCEAN.md) (`d droplet`).
Gumdrop keeps configuration on the workstation and only the containers
on the droplet. `drtctl` is for the case where the workstation *is* the
droplet.

## Where this lives

The CLI is `_scripts/drtctl/drtctl`. Bootstrap is not copied: the
`bootstrap` verb uploads `_e2e/lib/remote_bootstrap.sh` from this
checkout.

This folder has no Makefile. Project Makefiles include named fragments
in `_scripts` (`Makefile.projects` and the others), not this directory,
and `d.rymcg.tech list` only considers top-level directories whose names
do not start with `_`. `make` does not build or install `drtctl`.
Provider scripts are not executable, so shell completion does not offer
them as commands.

| Path | What |
|---|---|
| `_scripts/drtctl/drtctl` | The CLI. `drtctl --help` lists the verbs. |
| `_scripts/drtctl/lib/common.sh` | Inventory, dry-run, SSH, age, and S3 helpers. |
| `_scripts/drtctl/lib/cloud-init.yaml` | Shared cloud-init: Docker, the admin user, both SSH keys, key-only sshd. |
| `_scripts/drtctl/providers/digitalocean.sh` | DigitalOcean driver (droplet, firewall, DNS, Spaces teardown). |
| `_scripts/drtctl/providers/README.md` | The provider contract. |
| `DRTCTL_AGENT.md` | Short instructions for an assistant driving this tool. `SKILL.md` in this directory is a symlink to that file. |
| `_e2e/lib/remote_bootstrap.sh` | Sworkstation bootstrap. Shared with the e2e suite. |

`init --provider <name>` selects the driver (default `digitalocean`,
also the default when an older inventory has no `PROVIDER`). Core verbs
do not assume the provider owns DNS. DigitalOcean creates its records
inside `providers/digitalocean.sh`.

## State (not in this repo)

Nothing in the checkout names a domain, a droplet, or a key. Point
`DRTCTL_STATE_DIR` at a directory outside the repo. The default is
`${XDG_DATA_HOME:-~/.local/share}/drtctl`.

| Path under the state dir | What |
|---|---|
| `inventory/<name>.env` | Non-secret settings. Provider fields are prefixed (`DO_*` for DigitalOcean). |
| `ssh/<name>/` | The bot's SSH private key and `known_hosts` (mode 0700). |
| `logs/` | Scratch output, including a ciphertext file during `export-env`. |

The inventory is sourceable shell, mode 0600. It must not contain
passwords, tokens, or private keys. The user's SSH *public* key is
stored there so the droplet can be rebuilt.

Durability for the repo and the `.env` files on the droplet is the
droplet's weekly DigitalOcean backups (included at creation; 20% of the
droplet price). `export-env` to a Spaces bucket is optional and uploads
SOPS ciphertext only. Encryption requires the user's own age public key
(`--user-age-recipient`). The private key stays with the user.

## Requirements

On the machine that runs `drtctl`: `bash`, `ssh`, `doctl`, `jq`, `curl`,
`dig`, `openssl`, `git`, and `ssh-keygen`. `doctl` must be authenticated
(`DIGITALOCEAN_ACCESS_TOKEN`, or `doctl auth init`) before any verb that
talks to DigitalOcean. A dry-run does not need a token.

The domain's DNS zone must be hosted at DigitalOcean, and the
registrar's nameservers must be DigitalOcean's. `up-infra` checks both.

## Usage

Run it from a checkout of this repository:

```bash
_scripts/drtctl/drtctl --help
_scripts/drtctl/drtctl list
_scripts/drtctl/drtctl init myserver --provider digitalocean \
  --domain example.com --subdomain lab \
  --user-pubkey ~/.ssh/id_ed25519.pub
_scripts/drtctl/drtctl plan myserver
```

`init` writes the inventory and creates the bot key. Re-run it to change
one setting; omitted flags keep their previous value (or the default, on
the first run).

Defaults: region `nyc3`, size `s-2vcpu-4gb`, image `debian-13-x64`,
admin user `admin`, git `https://github.com/EnigmaCurry/d.rymcg.tech.git`
at `master`, timezone `Etc/UTC`, Let's Encrypt production, app source
range `0.0.0.0/0`, backups Sunday at 04:00 UTC.

### Verbs

Local (no DigitalOcean API calls):

| Verb | What it does |
|---|---|
| `init` | Create or update the inventory. Also creates the bot key. |
| `confirm-user-key --fingerprint SHA256:...` | Record that the operator confirmed their own public key. Required before `up-infra`. |
| `keygen` | Create the bot key if it is missing. |
| `rekey` | Retire the bot key and print the new public key, plus commands to install it with the operator's own key. |
| `plan` | Print the droplet, cost (including weekly backups), DNS records, firewall, and both key fingerprints. Read-only. |
| `show`, `list` | Print one inventory, or list names. |

Build, in order:

| Verb | What it does |
|---|---|
| `up-infra --yes` | DO SSH keys, tag `drtctl:<name>`, firewall, droplet with weekly backups, DNS, then wait for SSH, cloud-init, and Docker. Idempotent. |
| `bootstrap` | Upload `_e2e/lib/remote_bootstrap.sh`, run it as the admin user, then write the root `.env_<name>` with `config-dist` and `reconfigure` (never the interactive `make config`). |
| `up-core --yes` | acme-dns, Traefik with an acme.sh wildcard via acme-dns, the `_acme-challenge` CNAME, a live certificate, and whoami. |
| `app-add <project> [instance] [KEY=VAL ...]` | Install a project. Copies `.env-dist` only when no config exists, generates the passwords the wizard would have made, and sets the hostname, `<PREFIX>_INSTANCE`, and ipallowlist. |
| `app-set <project> [instance] KEY=VAL ... [--no-install] [--yes]` | Change settings. `--yes` is required for auth, TLS, routing, and source-range keys. |
| `upgrade [--apply --yes]` | Show upstream changes. `--apply` checks out the configured ref, syncs image and version variables from `.env-dist`, and reinstalls apps whose versions changed. |

Operate:

| Verb | What it does |
|---|---|
| `status [--offline]` | Droplet, backup policy and completed backups, firewall, and (unless `--offline`) repo commit, projects, memory, disk, restarting containers, OOM kills. |
| `health` | `status` plus the HTTPS code and certificate for every installed app. A staging or otherwise untrusted issuer is reported next to the code (`200 staging/untrusted issuer`), not as a failed probe. |
| `ssh [command...]` | Shell, or one command, as the admin user. |
| `run -- command...` | Run in the repo directory with this server's Docker context. |
| `backup-now --yes` | On-demand droplet snapshot (billed per GiB-month). |
| `export-env --yes` | SOPS-encrypted `d export-env`, uploaded to any S3 endpoint (`S3_ENDPOINT`, `S3_BUCKET`, `S3_PREFIX`). Skipped unless `S3_BUCKET` is set. Refuses unless `USER_AGE_RECIPIENT` is set. Credentials come from `S3_CREDS_FILE` or `S3_ACCESS_KEY_ID` / `S3_SECRET_ACCESS_KEY` (older `SPACES_ACCESS_KEY_ID` / `SPACES_SECRET_ACCESS_KEY` still work). |
| `destroy --yes --confirm-name <name> --delete-backups [--keep-dns] [--delete-user-key]` | Tear down the host. `--delete-backups` is required when the provider reports backups (a DigitalOcean droplet with weekly backups deletes those backups with the droplet). `--delete-user-key` is opt-in. |
| `storage-destroy --yes --delete-backups` | Empty and delete the export bucket when the provider can, then clear `S3_BUCKET`, `S3_ENDPOINT`, and `S3_REGION`. `spaces-destroy` is the same verb. |

A non-default app instance is reached at `<project>-<instance>.<root>`.
The default instance is `<project>.<root>`.

## Safety

Every verb that creates, changes, or deletes DigitalOcean resources
refuses to run without `--yes`. That includes `up-infra`, `up-core`,
`upgrade --apply`, `backup-now`, `export-env`, `rekey --update-do`, and
`destroy`.

`destroy` also requires `--confirm-name` equal to the inventory name.
Before it deletes, it checks that the droplet carries the tag
`drtctl:<name>` and refuses otherwise. Deleting a droplet deletes its
automatic DigitalOcean backups, so that also requires `--delete-backups`.
Snapshots taken with `backup-now` are kept. The user's account SSH key
(`drtctl-<name>-user`) is kept unless you pass `--delete-user-key`.

`storage-destroy` (alias `spaces-destroy`) deletes the export bucket,
every object in it, and the provider's keys for this server. That also
requires `--yes` and `--delete-backups`. On DigitalOcean it creates a
temporary fullaccess Spaces key (CreateBucket and DeleteBucket need
one), uses it, and deletes it before returning.

`up-infra` refuses until `confirm-user-key` has recorded the fingerprint
of the public key currently in the inventory. Replacing the key with
`init --user-pubkey` clears that confirmation.

`app-set` requires `--yes` when a variable name matches auth, OAuth,
mTLS, TLS, ACME, certificates, source range, host, entrypoint, router,
port, public address, middleware, or compose profiles.

`app-add` does not overwrite an existing `.env_<context>_<instance>`.
It applies only the `KEY=VAL` pairs you passed. Generated passwords and
other secret values are not printed; the command reports the variable
name.

`DRTCTL_DRY_RUN=1` prints mutating `doctl` and `ssh` commands instead of
running them, and does not write placeholder resource IDs into the
inventory. `init` and `confirm-user-key` still save, because they only
touch the state directory. `DRTCTL_DRY_RUN_READS=1` lets a dry-run
perform read-only `doctl` and SSH lookups (for example the size price
in `plan`).

### Firewall

`up-infra` opens inbound TCP 22, 80, and 443, TCP and UDP 53, and ICMP,
from `0.0.0.0/0` and `::/0`, plus all outbound TCP, UDP, and ICMP.
The acme-dns API port **2890 stays closed**. Traefik on the droplet
reaches acme-dns locally, and `up-core` checks the API with curl from
the droplet rather than from the operator's machine.

Per-app exposure is Traefik's ipallowlist (`--app-sourcerange`), not
the DigitalOcean firewall. Apps that do their own ACME stay open
(`0.0.0.0/0`) so TLS-ALPN can complete.

### Try it without creating anything

```bash
export DRTCTL_STATE_DIR=/tmp/drtctl-dry
export DRTCTL_DRY_RUN=1
_scripts/drtctl/drtctl init demo --provider digitalocean \
  --domain example.com --subdomain lab \
  --user-pubkey ~/.ssh/id_ed25519.pub
# use the fingerprint init prints:
_scripts/drtctl/drtctl confirm-user-key demo --fingerprint 'SHA256:...'
_scripts/drtctl/drtctl plan demo
_scripts/drtctl/drtctl up-infra demo --yes
_scripts/drtctl/drtctl bootstrap demo
_scripts/drtctl/drtctl destroy demo --confirm-name demo --delete-backups
```

No DigitalOcean token is required. `up-infra` and `destroy` in this mode
print the `doctl` commands and do not store fake droplet IDs.

## Lifecycle notes

`up-infra` is safe to re-run after a failure. It reuses an existing tag,
SSH key (matched by fingerprint), firewall, and droplet (matched by
name and the `drtctl:<name>` tag). It will not adopt a droplet of the
same name that lacks the tag.

`bootstrap` clones `GIT_URL` at `GIT_REF` to
`~admin/git/vendor/enigmacurry/d.rymcg.tech` and creates a Docker
context named after the server, which ssh's to `root@localhost`. The
context description is "Created by drtctl bootstrap". The e2e suite
leaves the default description unchanged.

`up-core` then `app-add` install whoami at `https://whoami.<root>`.

`rekey` does not change the DigitalOcean account unless you pass
`--update-do --yes`. The account copy of the bot key only matters for a
later droplet create or rebuild. Until the operator appends the new
public key, SSH from `drtctl` fails; `status` says so.

`export-env` refuses to run unless the inventory has the user's age
public key (`drtctl init <name> --user-age-recipient age1...`). A bot
recipient (`--bot-age-recipient`) or an extra list (`--age-recipients`)
can be added, and neither one is enough on its own. The command also
refuses to upload a file that does not look SOPS-encrypted, and the
S3 secret is not printed (the dry-run line says `--user <redacted>`).

### The user's age key

The user creates this key on their own machine, before the first
`export-env`. Only the public key is shared.

```bash
# https://github.com/FiloSottile/age
age-keygen -o key.txt
age-keygen -y key.txt
```

`age-keygen -y` prints `age1...`. That public key is what goes in the
inventory. The private key is the contents of `key.txt` (`AGE-SECRET-KEY-1...`).
The user stores that file in their password manager (KeePass or
KeePassXC, 1Password, or Bitwarden, as a secure note or an attachment),
keeps it off the server, and does not paste it into chat. If a private
key is pasted, treat it as exposed and have them generate a new one.

Restore on a machine that has the private key, not on the droplet.
Download the Spaces object, then either:

```bash
export SOPS_AGE_KEY_FILE=/path/to/key.txt
sops --decrypt --input-type dotenv --output-type dotenv backup.sops.env > backup.env
```

or, with the same `SOPS_AGE_KEY_FILE` (SOPS also reads
`~/.config/sops/age/keys.txt`):

```bash
d restore-env backup.sops.env
```

See [BACKUP_ENV.md](../../BACKUP_ENV.md).

## Troubleshooting

* **`up-infra` says the domain is not DigitalOcean's.** The zone may
  exist in the account while the registrar still delegates elsewhere.
  Only a change at the registrar fixes that.
* **SSH resets just after create.** cloud-init is still running.
  `drtctl` retries SSH exit 255. Re-run the same verb.
* **SSH "Permission denied".** The bot key on the droplet does not match
  the state dir. Use `rekey`.
* **No certificate after `up-core`.** Check `dig NS acme-dns.<root>`,
  then `drtctl run <name> -- make -C traefik logs-out service=acme-sh`
  and `make -C acme-dns logs-out`. Do not destroy and recreate the same
  name to retry: acme-dns's own certificate is limited to 5 per week.
  Staging (`--acme-ca staging`) is expected to serve a staging issuer.
* **An app returns 404 or the Traefik default certificate.** The router
  did not match. Check `<PREFIX>_TRAEFIK_HOST` with
  `drtctl run <name> -- make -C <project> dotenv_get var=...`.
* **An app returns 403.** The ipallowlist does not include the caller.
* **Disk full.** `drtctl run <name> -- docker system df`. `app-add`
  prunes the build cache once the disk is 80% full. Ask before deleting
  volumes.
* **A verb fails halfway.** Phases are recorded in the inventory. Fix
  the cause and re-run the same verb.

## Assistant use

[`DRTCTL_AGENT.md`](../../DRTCTL_AGENT.md) is the short brief: when to use `drtctl`, which
questions to ask, the confirmation rules, and which verb to run.
