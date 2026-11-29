# Administer a d.rymcg.tech server on DigitalOcean (drtctl)

Use this when the user wants a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) server built, changed, upgraded, backed up, or torn down on a DigitalOcean droplet, with the checkout and the `.env` files living on that droplet.

The tool is `_scripts/digitalocean/drtctl` in a checkout of this repository (`drtctl --help` lists the verbs). Human details and troubleshooting are in `_scripts/digitalocean/README.md`. Follow the repo `AGENTS.md` as well: never overwrite an existing `.env_*`, and do not drive `make config`.

## Model

The droplet is a self-contained sworkstation (the `_e2e` model). SSH in and run `make` / `d.rymcg.tech` there. Do not copy `.env` files off the droplet, and do not print their values, generated passwords, or tokens.

`drtctl` uses `doctl` (`DIGITALOCEAN_ACCESS_TOKEN`) and SSH with its own key. Per-server state is outside the repo:

- `DRTCTL_STATE_DIR` (default `~/.local/share/drtctl`, or `$XDG_DATA_HOME/drtctl`)
- `inventory/<name>.env` — non-secret settings and DigitalOcean IDs
- `ssh/<name>/` — the bot SSH key and `known_hosts`
- `logs/` — scratch

Set `DRTCTL_STATE_DIR` if the default is not the right place. The checkout must not contain a domain, droplet name, or key.

Weekly DigitalOcean backups are turned on at creation. `export-env` to Spaces is optional, and it refuses to run until the user's own age public key is in the inventory.

Before asking anything, run `drtctl list` and `drtctl show <name>`. Ask only for what is missing.

## Interview (ask only the gaps)

Group the questions and offer the defaults, so the user can agree in one reply.

1. **Server.** Short lowercase name (droplet name, tag `drtctl:<name>`, Docker context). Region (default `nyc3`). Size (default `s-2vcpu-4gb`; say the monthly price). Image (default `debian-13-x64`).
2. **Domain.** A DigitalOcean-managed zone (`doctl compute domain list`) and a subdomain, or `@` for the apex. Apps are served as `<app>.<root>`. The registrar must delegate to DigitalOcean. `up-infra` checks this.
3. **TLS.** Wildcard via self-hosted acme-dns (the default). Production or staging Let's Encrypt (default production), and an optional notice email.
4. **SSH.** Port 22 is open to the world, key-only, with no source-IP allowlist. Ask for the user's own SSH public key (paste or a path). Both that key and the bot key are installed.
5. **Who can reach apps.** Traefik ipallowlist for new apps (default `0.0.0.0/0`).
6. **Timezone** (default `Etc/UTC`) and the git URL and ref to track (default upstream `master`).
7. **Backups.** Weekly window: a weekday, and an hour in `0 4 8 12 16 20` UTC. If they want Spaces export, collect their age **public** key during this interview, before any `export-env`. Walk them through creating it (below). An assistant age key is optional and is not a substitute.
8. **Apps.** Which projects to install after the core, anything non-default (read the project's `.env-dist` on the droplet), and auth (none / basic / oauth2 / mTLS).

Record the answers with `init` (re-runnable; it also creates the bot key):

```
drtctl init <name> --domain D --subdomain S --region R --size Z --image I \
  --user-pubkey "<their key>" --timezone TZ --acme-ca production --acme-email E \
  --app-sourcerange CIDRS --backup-weekday SUN --backup-hour 4 \
  --user-age-recipient age1... [--bot-age-recipient age1...] \
  [--spaces-bucket B --spaces-region R]
```

### The user's age key (before any export-env)

Ask for this during the interview whenever Spaces export might be used. Do not run `export-env` until `init --user-age-recipient` has been recorded. Do not generate the key yourself, and do not keep the only copy.

The user does this on their own machine:

```bash
age-keygen -o key.txt
age-keygen -y key.txt
```

`age-keygen -y` prints the public key (`age1...`). That is the only line they send. The private key is the contents of `key.txt` (`AGE-SECRET-KEY-1...`). They store that file in their password manager (KeePass or KeePassXC, 1Password, or Bitwarden, as a secure note or an attachment). It stays off the server. They never paste it into chat. If a private key shows up in chat, treat it as exposed: stop, tell them to generate a new key, and do not record the exposed one.

`drtctl init` rejects `AGE-SECRET-KEY-` values. `--bot-age-recipient` (or the older `--age-recipients`) may add an extra recipient. `export-env` still refuses if `USER_AGE_RECIPIENT` is empty.

To restore, on a machine that has the private key (not the droplet): download the Spaces object, then

```bash
export SOPS_AGE_KEY_FILE=/path/to/key.txt
sops --decrypt --input-type dotenv --output-type dotenv backup.sops.env > backup.env
```

or `d restore-env backup.sops.env` with `SOPS_AGE_KEY_FILE` set (SOPS also reads `~/.config/sops/age/keys.txt`).

## Safety

Wait for a clear yes in chat. Every verb that changes DigitalOcean refuses to run without `--yes`.

- **Before `up-infra`:** run `drtctl plan <name>` and show the droplet size, region, and image, the monthly cost including weekly backups, every DNS record, every firewall rule, and both SSH key fingerprints. Then `drtctl up-infra <name> --yes`.
- **The user's key:** `init` prints the fingerprint. Ask if it is their key. Only after they say yes, run `drtctl confirm-user-key <name> --fingerprint SHA256:...`. `up-infra` refuses until this matches. Changing the key clears the confirmation.
- **`destroy`:** the user must type the droplet name. Pass that exact string to `--confirm-name`, and pass `--yes`. The droplet must carry the tag `drtctl:<name>`. Do not destroy to retry a certificate: the acme-dns name is limited to 5 certificates per week.
- **Backups are a separate question.** Automatic DigitalOcean backups are deleted with the droplet. Spaces export objects are deleted only by `spaces-destroy`. Do not fold that into the destroy yes. Ask, on its own: do they accept losing those backups? Suggest `backup-now` or `export-env` first if they need a copy that survives (snapshots from `backup-now` are kept when the droplet is destroyed; Spaces objects are not removed by `destroy`). Only after a clear yes, add `--delete-backups`. Without that flag, `destroy` (when a droplet id is set) and `spaces-destroy` refuse.
- **`spaces-destroy <name> --yes --delete-backups`** empties and deletes the export bucket and the drtctl Spaces keys, then clears `SPACES_BUCKET` and `SPACES_REGION`. It needs the same separate backup yes.
- **The user's DigitalOcean SSH key stays** unless they explicitly want it removed. Then pass `--delete-user-key`. The default is to keep `drtctl-<name>-user`.
- **DNS, auth, TLS, routing:** `up-core` creates the `_acme-challenge` CNAME and needs `--yes`. `app-set` needs `--yes` for keys that match auth, TLS, host, port, source range, entrypoint, or profiles. Say the URL and who can reach a newly exposed app.
- **Spend:** `backup-now`, resizing, extra volumes, or reserved IPs each need a yes and the price.
- **Upgrades:** `drtctl upgrade <name>` is read-only. `drtctl upgrade <name> --apply --yes` only after a yes.
- No confirmation for `plan`, `show`, `list`, `status`, `health`, read-only `run` (`status`, `logs-out`, `dotenv_get`), or `DRTCTL_DRY_RUN=1`.
- Never print `.env` values, generated passwords, tokens, or private keys. Never ask for an age private key. Only `age1...` public keys go in the inventory.

Firewall from `up-infra`: inbound TCP 22, 80, 443; TCP and UDP 53; ICMP. The acme-dns API port 2890 stays closed. Traefik reaches it on the droplet.

## Which verb

1. `init`, then `confirm-user-key`. Optional check: `DRTCTL_DRY_RUN=1 drtctl up-infra <name> --yes`.
2. `plan`. Get a yes.
3. `up-infra <name> --yes` — keys, tag, firewall, droplet with weekly backups, DNS, wait for cloud-init. Idempotent.
4. `bootstrap <name>` — runs this checkout's `_e2e/lib/remote_bootstrap.sh` on the droplet, then writes the root `.env_<name>`.
5. `up-core <name> --yes` — acme-dns, Traefik wildcard, `_acme-challenge` CNAME, live certificate, whoami. Tell the user when `https://whoami.<root>` works.
6. `app-add <name> <project> [instance] [KEY=VAL ...]`. A non-default instance is `<project>-<instance>.<root>`. Later changes: `app-set`.

Day to day: `health` (report problems unless a full report was asked for), `run` for logs and `dotenv_get`, `upgrade` then `--apply --yes` then `health`, `backup-now --yes` before risky changes. `export-env --yes` only after the user's age public key is in the inventory and they have confirmed the upload.

`rekey <name>` retires the bot key and prints the new public key and the commands the user runs with their own key. Wait until they say it is installed, then `status`. `rekey <name> --update-do --yes` replaces the key stored in the DigitalOcean account (only for a later create or rebuild).

`DRTCTL_DRY_RUN=1` prints mutating `doctl` and `ssh` commands and does not create resources. Verbs are idempotent: fix the cause and re-run the same one.
