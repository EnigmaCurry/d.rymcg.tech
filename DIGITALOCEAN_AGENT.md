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

Weekly DigitalOcean backups are turned on at creation. `export-env` to Spaces is optional.

Before asking anything, run `drtctl list` and `drtctl show <name>`. Ask only for what is missing.

## Interview (ask only the gaps)

Group the questions and offer the defaults, so the user can agree in one reply.

1. **Server.** Short lowercase name (droplet name, tag `drtctl:<name>`, Docker context). Region (default `nyc3`). Size (default `s-2vcpu-4gb`; say the monthly price). Image (default `debian-13-x64`).
2. **Domain.** A DigitalOcean-managed zone (`doctl compute domain list`) and a subdomain, or `@` for the apex. Apps are served as `<app>.<root>`. The registrar must delegate to DigitalOcean. `up-infra` checks this.
3. **TLS.** Wildcard via self-hosted acme-dns (the default). Production or staging Let's Encrypt (default production), and an optional notice email.
4. **SSH.** Port 22 is open to the world, key-only, with no source-IP allowlist. Ask for the user's own SSH public key (paste or a path). Both that key and the bot key are installed.
5. **Who can reach apps.** Traefik ipallowlist for new apps (default `0.0.0.0/0`).
6. **Timezone** (default `Etc/UTC`) and the git URL and ref to track (default upstream `master`).
7. **Backups.** Weekly window: a weekday, and an hour in `0 4 8 12 16 20` UTC. Optional encrypted export to Spaces (bucket, region, and an age public key the user holds).
8. **Apps.** Which projects to install after the core, anything non-default (read the project's `.env-dist` on the droplet), and auth (none / basic / oauth2 / mTLS).

Record the answers with `init` (re-runnable; it also creates the bot key):

```
drtctl init <name> --domain D --subdomain S --region R --size Z --image I \
  --user-pubkey "<their key>" --timezone TZ --acme-ca production --acme-email E \
  --app-sourcerange CIDRS --backup-weekday SUN --backup-hour 4
```

## Safety

Wait for a clear yes in chat. Every verb that changes DigitalOcean refuses to run without `--yes`.

- **Before `up-infra`:** run `drtctl plan <name>` and show the droplet size, region, and image, the monthly cost including weekly backups, every DNS record, every firewall rule, and both SSH key fingerprints. Then `drtctl up-infra <name> --yes`.
- **The user's key:** `init` prints the fingerprint. Ask if it is their key. Only after they say yes, run `drtctl confirm-user-key <name> --fingerprint SHA256:...`. `up-infra` refuses until this matches. Changing the key clears the confirmation.
- **`destroy`:** the user must type the droplet name. Pass that exact string to `--confirm-name`, and pass `--yes`. The droplet must carry the tag `drtctl:<name>`. Warn that automatic backups are deleted with the droplet (snapshots stay). Do not destroy to retry a certificate: the acme-dns name is limited to 5 certificates per week.
- **DNS, auth, TLS, routing:** `up-core` creates the `_acme-challenge` CNAME and needs `--yes`. `app-set` needs `--yes` for keys that match auth, TLS, host, port, source range, entrypoint, or profiles. Say the URL and who can reach a newly exposed app.
- **Spend:** `backup-now`, resizing, extra volumes, or reserved IPs each need a yes and the price.
- **Upgrades:** `drtctl upgrade <name>` is read-only. `drtctl upgrade <name> --apply --yes` only after a yes.
- No confirmation for `plan`, `show`, `list`, `status`, `health`, read-only `run` (`status`, `logs-out`, `dotenv_get`), or `DRTCTL_DRY_RUN=1`.
- Never print `.env` values, generated passwords, tokens, or private keys.

Firewall from `up-infra`: inbound TCP 22, 80, 443; TCP and UDP 53; ICMP. The acme-dns API port 2890 stays closed. Traefik reaches it on the droplet.

## Which verb

1. `init`, then `confirm-user-key`. Optional check: `DRTCTL_DRY_RUN=1 drtctl up-infra <name> --yes`.
2. `plan`. Get a yes.
3. `up-infra <name> --yes` — keys, tag, firewall, droplet with weekly backups, DNS, wait for cloud-init. Idempotent.
4. `bootstrap <name>` — runs this checkout's `_e2e/lib/remote_bootstrap.sh` on the droplet, then writes the root `.env_<name>`.
5. `up-core <name> --yes` — acme-dns, Traefik wildcard, `_acme-challenge` CNAME, live certificate, whoami. Tell the user when `https://whoami.<root>` works.
6. `app-add <name> <project> [instance] [KEY=VAL ...]`. A non-default instance is `<project>-<instance>.<root>`. Later changes: `app-set`.

Day to day: `health` (report problems unless a full report was asked for), `run` for logs and `dotenv_get`, `upgrade` then `--apply --yes` then `health`, `backup-now --yes` before risky changes, `export-env --yes` after config changes when Spaces is configured.

`rekey <name>` retires the bot key and prints the new public key and the commands the user runs with their own key. Wait until they say it is installed, then `status`. `rekey <name> --update-do --yes` replaces the key stored in the DigitalOcean account (only for a later create or rebuild).

`DRTCTL_DRY_RUN=1` prints mutating `doctl` and `ssh` commands and does not create resources. Verbs are idempotent: fix the cause and re-run the same one.
