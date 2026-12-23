# e2e - end-to-end smoke test / installer for d.rymcg.tech

This directory contains a fully automated end-to-end test of the
d.rymcg.tech ecosystem on a single DigitalOcean droplet. Given a
DigitalOcean API token and a subdomain to own, it provisions
everything from nothing - droplet, DNS, TLS, Traefik, and a sampling
of apps - with zero interaction, and then verifies every app's HTTPS
route from the outside.

It is a smoke test today, but it is structured to grow into an
automatic installer that an end user could employ.

## Suites

The script runs one of two test suites:

- **`full`** - the complete d.rymcg.tech install on a fresh server:
  droplet + DNS + Traefik + self-hosted acme-dns + a sampling of apps,
  verified over HTTPS. The config supplies a domain. The public
  subdomain is a new pronounceable name for each fresh provision.
- **`workstation`** - sets up *only* the workstation tooling: the
  Docker **CLI** (not the Docker server), uv, the d.rymcg.tech repo and
  CLI on `PATH`. No DNS records, no firewall, no server apps. A
  d.rymcg.tech workstation controls remote Docker servers; it is not
  one itself. Its config asks for no domain.

Both suites host the workstation files under an unprivileged `admin`
user (see below). The sections below describe the `full` suite.

## What the full suite does

1. **provision**: uploads an SSH key, creates a firewall
   (22/80/443, 53 tcp+udp and 2890 for acme-dns), and creates a Debian
   droplet whose cloud-init installs Docker
   (`_scripts/gumdrop_user_data/docker-debian.yaml`). Disables `ufw`
   (the DigitalOcean firewall is the real firewall).
2. **dns**: creates `A` records for the subdomain, its wildcard, and
   the acme-dns names, plus the `NS` delegation for acme-dns - all in
   your DigitalOcean-managed zone via `doctl`.
3. **bootstrap**: turns the droplet into a self-contained
   "sworkstation" (`lib/remote_bootstrap.sh`). The workstation files
   (repo clone, `~/.config`, `~/.ssh`, docker CLI config) live under an
   unprivileged **`admin`** user (in the `sudo` and `docker` groups,
   created by cloud-init with your SSH key). `_scripts/drtctl/drtctl`
   uploads this same `lib/remote_bootstrap.sh` when it bootstraps a
   long-lived server
   ([_scripts/drtctl/README.md](../_scripts/drtctl/README.md)).
   The script installs the
   workstation packages and uv, creates an SSH Docker context that
   logs in as **root@localhost** (so host-side operations like
   `make traefik traefik-user` can create system users), adds bash
   shell integration, and clones d.rymcg.tech from a git remote you
   choose (default: the public upstream `master` - i.e. it tests
   exactly what a new user would get). All phases from here on run as
   `admin`; infra provisioning (cloud-init, firewall) runs as root.
4. **rootconfig**: creates the root `.env_{CONTEXT}` non-interactively
   (`make config-dist` + `make reconfigure`), never using the
   interactive wizards.
5. **acme-dns**: installs the self-hosted
   [acme-dns](../acme-dns) server (the TOUR.md path) and waits for it
   to answer DNS and serve its own TLS.
6. **traefik**: configures Traefik with acme.sh + acme-dns and a
   wildcard certificate for `*.SUB.DOMAIN`, registers with acme-dns,
   creates the `_acme-challenge` CNAME automatically, and waits for
   the certificate to go live.
7. **apps**: installs each app non-interactively
   (`config-dist` → `reconfigure` → `override` → `install` → `wait`).
   Default set: whoami, datetime, it-tools, excalidraw, privatebin.
8. **verify**: curls every app's URL from your workstation and checks
   the HTTP code and the served certificate.
9. **summary**: prints a PASS/FAIL table. Exit code 0 = all passed,
   1 = an infrastructure phase failed, 2 = an app failed verification.

The droplet is **kept** by default - it remains a fully usable
sworkstation you can ssh into. Use `destroy` to tear everything down.

## Requirements

* `doctl`, `ssh`, `git`, `jq`, `curl`, `dig`, `openssl` on your PATH.
* **doctl authenticated to your DigitalOcean account** with write
  access. Authenticate once with:

  ```bash
  doctl auth init   # paste a personal access token when prompted
  ```

  The e2e script never takes a token of its own - it uses whatever
  account doctl is logged into, so the token lives only in doctl's
  config. (See DigitalOcean's docs for creating a
  [personal access token](https://docs.digitalocean.com/reference/api/create-personal-access-token/).)
* A domain (or delegated zone) **managed by DigitalOcean DNS** (full
  suite only).
* An SSH public key (`~/.ssh/id_ed25519.pub` by default).

## Usage

Each test is a **named config**. You configure it once (interactive), then
run it; all settings come from the config file, not command-line arguments.
The form is `make <NAME> <action>`:

```bash
## 'd' is the d.rymcg.tech CLI alias (see WORKSTATION_LINUX.md). You can
## also run the tool directly as '_e2e/e2e.sh make myapp config'.

## Configure a full-install test called 'myapp' (interactive wizard):
d e2e make myapp config

## Run it (reads myapp.conf):
d e2e make myapp full
## Pin the public name instead of generating one:
d e2e make myapp full --subdomain bokatu

## Configure and run a workstation-only test called 'desk':
d e2e make desk config         # choose the 'workstation' suite
d e2e make desk workstation

## Inspect, re-run a phase, tear down, or purge:
d e2e make myapp status
d e2e make myapp phase traefik
d e2e make myapp destroy       # delete DO resources, keep the config
d e2e make myapp purge         # destroy + delete the local config

## List all configured tests:
d e2e list
```

`config` runs an interactive wizard (script-wizard) that asks for the suite,
region/size/image, SSH key, admin user, git remote/ref, and — for the full
suite — the domain, an optional pinned subdomain, Let's Encrypt CA
(staging/production), the app list, and the apps' IP source range. Answers
are written to `~/.config/d.rymcg.tech/e2e/<NAME>.conf`.

The public subdomain is not the config name. Leave it blank and each
fresh provision invents a 5–7 letter pronounceable label (`bokatu`,
`zemira`). It is stored in `<NAME>.state` as `E2E_RUN_SUBDOMAIN`, and
resume, `phase`, and `destroy` keep using it. Pass `--subdomain NAME`
to choose one. acme-dns always requests a **production** Let's Encrypt
certificate for `acme-dns.<subdomain>.<domain>`. Reusing one exact name
hits the duplicate-certificate limit (5 per week): no certificate is
issued and a stale issue lock can stall the run. A new label avoids that.
Droplets are tagged `drymcg-e2e` and `run-<subdomain>`, so `d e2e list`
can still find a random-named run after the state file is gone.

The default size is `s-2vcpu-4gb` and the default region is `nyc2`.
DigitalOcean currently returns HTTP 422 for that size in `nyc3`. If
droplet create fails with 422, pick another region for that size. The
harness prints this when it sees a 422.

Running `config` again on an existing test doesn't repeat every question. It
opens a menu listing each setting with its current value: pick one to change
it, "Walk through all questions" to redo the whole wizard, then "Save and
exit" (or "Exit without saving"). You can also edit the `.conf` by hand.

Running an action with no config errors and tells you to run `config` first.

A few options can still be passed per-run to override the config:
`--apps LIST`, `--timeout SECS`, `--keep-going`, `--reinstall`, `--reset-env`, `--yes`.

Every run logs everything (including all remote output) to
`~/.config/d.rymcg.tech/e2e/logs/<NAME>-<timestamp>.log`. Beside the log:

* `.installs.tsv` gets one row per app as it finishes (installed, FAILED or
  already-verified, and how many seconds it took), so a run that dies
  partway still leaves a record.
* `.results.tsv` holds the verify results (the summary table), written at
  the summary or when a run fails.
* `.resources.txt` is a snapshot taken after verify: `free -m`, disk, the
  25 containers using the most memory, containers that have restarted, and
  kernel OOM kills. Use it to size the droplet for the next run.

The summary also lists the ten slowest installs.

The script also records resource IDs in
`~/.config/d.rymcg.tech/e2e/<NAME>.state` so `destroy` can find them even
if a run dies halfway. All phases are idempotent: re-running the same
command reuses the droplet, DNS records, and env files that already
exist, so resuming after a failure is just re-running it. Use
`--reset-env` to wipe the remote `.env` files and reconfigure from scratch.

## Expected runtime

A first `full` run takes roughly 15-25 minutes: droplet + cloud-init
(~4 min), workstation bootstrap (~4 min), acme-dns + its own
certificate (~2-5 min, DNS propagation dependent), Traefik + wildcard
certificate (~3-6 min), and ~1 min per app. A repeat run on an
existing droplet completes in a few minutes.

## Platform services and functional tests

Some apps need another service before they can work. `lib/platform.sh`
sets these up automatically: selecting an app pulls in its provider
first (see `app_deps` in `e2e.sh`).

| Provider | Set up by e2e | Used by |
|---|---|---|
| step-ca | init (keeps the admin provisioner password it prints once), x509 policy for the test domain, root fingerprint, one-time tokens, Traefik reload so `step_ca_mTLS@file` is loaded | mosquitto, nats, grimoire |
| authentik | OIDC issuer at `id.<root>`, users `e2e-member` / `e2e-outsider` / `e2e-admin` and `ak-member` / `ak-admin` / `ak-outsider`, groups `e2e:allowed`, `forgejo-users`, `forgejo-admins`. Admin UI and `/api/v3/admin` are limited to the droplet and the Docker bridge; login and OIDC stay on the shared allowlist | oauth2-proxy, forgejo |
| forgejo | local users for Woodpecker (`e2e-admin`, `e2e-member`, `e2e-outsider`), org `e2e` / team `allowed`, Woodpecker's OAuth2 app, and an Authentik OIDC source. The Traefik router stays direct (no oauth2-proxy in front) | woodpecker, and itself as an Authentik client |
| minio | one bucket and user per consumer | s3-proxy, nextcloud backups |
| sysbox runtime | `sysbox-ce` installed on the droplet | sysbox-systemd |

## Authentik as the identity provider

Configure a full-suite test whose git ref is this branch (the droplet
clones `E2E_GIT_REF`; `master` does not include this wiring yet). Use
Let's Encrypt staging or production. Then run:

```bash
_e2e/e2e.sh make authentik config
## git ref: cursor/add-authentik-oidc-9554

_e2e/e2e.sh make authentik full --apps authentik,oauth2-proxy,forgejo,grimoire
```

A shorter run installs only Authentik, oauth2-proxy, and Forgejo, then
runs revocation, git-oidc, and oauth2-forgejo. It skips verify, reboot,
and upgrade. Teardown is the same `destroy` command as a full run:

```bash
_e2e/e2e.sh make authentik idp
_e2e/e2e.sh make authentik destroy --yes
```

After `verify`, the full suite also runs five phases. Each can be
re-run alone (`d e2e make authentik phase revocation`). Together they
add about 15–20 minutes, most of it the reboot, two oauth2-proxy
reinstalls, and the extra sign-ins:

* `revocation` — drop `ak-admin` from `forgejo-admins` and sign in again
  (Forgejo clears site admin from the group claim on that login), then
  deactivate `e2e-member` and expect both whoami-oauth and Forgejo to
  refuse the login. Membership and `is_active` are restored afterward.
* `git-oidc` — the passwordless OIDC user creates a repository, pushes
  over HTTPS with an access token, pushes over SSH on port 2222, and
  the clone contains both commits.
* `oauth2-forgejo` — point oauth2-proxy at Forgejo (a local user in
  org `e2e` team `allowed`, and an outsider), reinstall, and check
  sign-in, the group allow and deny, and a sign-out that only clears
  the oauth2-proxy cookie. An env with `SELECTED_PROVIDER=forgejo` and
  no groups-claim line is checked first. Then the provider is switched
  back to Authentik and one sign-in is checked again, so reboot and
  upgrade still see Authentik.
* `reboot` — reboot the droplet, wait until container healthchecks
  settle, then re-check Authentik, one oauth2-proxy sign-in, one
  Forgejo OIDC sign-in, and the Grimoire mTLS suite.
* `upgrade` — point both providers back at
  `default-provider-invalidation-flow`, keep the signed-in session,
  run `make authentik install` (blueprint apply plus
  `ensure-invalidation-flow`), and check the providers switched, the
  users are still there, and one logout ends both sessions.

A full run whose `--apps` list does not include authentik skips these
phases. `revocation` and `git-oidc` also need forgejo;
`oauth2-forgejo` needs oauth2-proxy, forgejo, and authentik;
`upgrade` also needs oauth2-proxy.

`oauth2-proxy` pulls in authentik and installs the whoami and datetime
OAuth instances. `forgejo` pulls in authentik and registers the OIDC
source. `grimoire` pulls in step-ca and, because oauth2-proxy is listed,
the `grimoire-oauth` instance (mTLS, basic-or-oauth sentry, and `/mcp`).
The admin CIDR check expects the runner to be outside the droplet: it
curls `id.<root>` from the workstation.

Values the platform produces (fingerprint, passwords, client secrets,
S3 keys) are kept on the droplet in
`~/.config/d.rymcg.tech/e2e-platform.env` (mode 0600), never locally.
An app's test vars read them as `@platform:<VAR>`.

Once an app's route verifies, its functional tests add their own result
rows (`app:check`):

* **mosquitto** and **nats:** publish/subscribe with step-ca client certs.
  Also checked: a connection without a cert is refused, and an
  unauthorized client is denied.
* **authentik:** `/-/health/live/`, OIDC discovery for the `oauth2-proxy`
  and `forgejo` clients, `/if/admin` and `/api/v3/admin` refused from the
  workstation (admin CIDR is the droplet plus the Docker bridge), and the
  login flow executor still answering.
* **oauth2-proxy** (Authentik is the issuer): whoami behind OAuth2, driven
  by `lib/oauth2_flow.py`, plus a blank-group whoami (`whoami-oauth-open`)
  and a datetime instance (`datetime-oauth`). datetime declares no Traefik
  service, so its browser and `OPTIONS` routers leave `service` unset and
  use the implicit one.
  * a browser navigation (`Sec-Fetch-Mode: navigate`, or `Accept: text/html`
    with no `Sec-Fetch-Mode`) redirects to `id.<root>`, and after the
    Authentik flow the browser is back on the path and query it asked for;
  * an API client (`Accept: application/json` or `*/*`, no `Sec-Fetch-*`)
    gets `401`, not a login redirect;
  * an Authentik user in group `e2e:allowed` gets in;
  * with a group set, an Authentik user outside that group gets 403; with
    the group blank, that user gets in;
  * spoofed identity headers don't pass, and a client `Authorization:
    Bearer` token does;
  * `https://oauth2-proxy.<root>/oauth2/sign_out?rd=<authentik end-session>`
    opens the provider invalidation flow (`default-invalidation-flow`,
    which logs the user out of Authentik). The harness runs that
    executor, does not POST to the display-only session-end stage, and
    stops when invalidation redirects away so it does not start the
    login flow. The next visit lands on
    `/if/flow/default-authentication-flow/` and the `authentik_session`
    cookie is gone;
  * a CORS preflight `OPTIONS` (`Origin` and `Access-Control-Request-Method`)
    reaches the app. Any other `OPTIONS` gets `401`;
  * the same browser redirect and API `401` are checked on datetime, and
    Traefik's log is checked for a missing-service error on those routers.
* **forgejo** (Authentik is the OIDC client; the router stays direct):
  * the `authentik` authentication source is registered;
  * `ak-member` (group `forgejo-users`) signs in through Authentik and is
    auto-registered, and is not a site admin;
  * `ak-admin` (group `forgejo-admins`) becomes a site admin;
  * `ak-outsider` (neither group) is denied by Authentik's application
    policy;
  * local `root` still signs in with the password stored in the platform env.

  Who is signed in is read from the Forgejo page (`Signed in as`, and the
  `/admin` link). `GET /api/v1/user` with that cookie returns 403: Forgejo
  requires a CSRF token for cookie auth. The suite also enables Traefik's
  `ssh` entrypoint, which Forgejo's git-over-SSH router uses, and leaves
  `FORGEJO_WEBHOOK_HOST` blank so no `Host("")` mirror-sync router is rendered.

  `_e2e/oauth2_router_live.sh` runs the same router checks against a local
  Traefik, including Grimoire's `/mcp` bypass with `step_ca_mTLS@file` on
  both the main router and the `/mcp` router. It also checks that
  forward-auth still sees `_oauth2_proxy` and that the backend does not,
  and that an unprotected whoami router strips `_oauth2_proxy` while
  keeping app cookies. It needs Docker, not DigitalOcean. The droplet
  suite does not start it.
* **grimoire** (pulls in **step-ca**): mTLS on the host, including `/mcp`,
  with HTTP basic auth as the sentry and `GRIMOIRE_MCP_BYPASS_AUTH=true`.
  The variable is `GRIMOIRE_MTLS_AUTH` (not `GRIMOIRE_MTLS`). When
  `oauth2-proxy` is in the app list as well, a second instance
  (`grimoire-oauth`) uses OAuth2 as the sentry with the same mTLS and bypass.
  Checked from the droplet, with step-ca client certificates:
  * `GET /` and `POST /mcp` with no client certificate fail the TLS handshake;
  * Traefik's log has no TLS-options conflict for the grimoire host, and the
    running `/mcp` router label is `tls.options=step_ca_mTLS@file`;
  * a step-ca certificate whose name is not `GRIMOIRE_MTLS_AUTHORIZED_CERTS`
    gets `403`;
  * the authorized certificate reaches sentry auth (`401` without the basic
    password, `200` with it; on the OAuth2 instance, a browser navigation
    is `302` and an API client is `401`);
  * `POST /integration-tokens` stays on the main router (`401` without the
    basic password). With the password it returns a `limp_it_` token;
  * `POST /mcp` with the authorized certificate and no bearer token is
    `401` from Grimoire (`WWW-Authenticate: Bearer`), not from sentry auth;
  * `POST /mcp` with that certificate and `Authorization: Bearer limp_it_…`
    returns `200` and a JSON-RPC `initialize` result.

  Select the apps in `config`, or pass them for one run:

  ```bash
  d e2e make mtls config
  d e2e make mtls full --apps grimoire
  ## Also install oauth2-proxy (and Authentik) and check the OAuth2 sentry:
  d e2e make mtls full --apps grimoire,oauth2-proxy
  ```

  `grimoire` depends on `step-ca`, so listing `grimoire` is enough for the
  basic-auth mTLS suite. With `oauth2-proxy` in the list, that instance's
  sentry is Authentik (oauth2-proxy depends on authentik). The mTLS and
  `/mcp` checks are unchanged. Traefik restarts itself after the step-ca bootstrap
  (the file provider does not watch by default). The suite waits for that
  reload: the running process must be newer than `step_ca_intermediate.crt`,
  which is when `step_ca_mTLS@file` is actually loaded.
* **woodpecker:** an org member logs in through Forgejo; an outsider is refused.
* **s3-proxy:** serves an object put into its bucket.
* **nextcloud:** a restic backup's snapshot lands in minio.
* **sysbox-systemd:** runs under `sysbox-runc`, with systemd as PID 1, booted.
* **tor** (optional; add `tor` to the app list): publishes a second whoami
  instance (`whoami-tor`) as a hidden service, through the tor app's nginx
  proxy. A throwaway Tor client on the droplet fetches the `.onion`
  address over the Tor network, and the check confirms whoami answered.
  The instance also admits `127.0.0.1/32`, since the proxy reaches
  Traefik over loopback.

Every app whose route verifies also gets a timezone row (`app:timezone`).
The run sets the root `DEFAULT_TIMEZONE` to `E2E_TIMEZONE` (default
`Pacific/Chatham`, +12:45/+13:45, an offset no container lands on by
accident; edit the `.conf` to change it). Each running container of the
app, across all its instances, is checked:

* **ok:** its `TZ` env matches, and `date +%z` inside it gives the
  expected offset.
* **na:** `TZ` matches, but the image has no `date` to confirm it
  (distroless/scratch).
* **missing:** no `TZ` at all. Database and cache sidecars stay on UTC
  on purpose, so this is counted but doesn't fail.
* **bad:** `TZ` differs, or the image ignores it (typically no tzdata).
  This fails the app.

The same pass also checks that no container was killed for running out of
memory. One that was gets an `app:oom` FAIL row, which only appears when
something was killed. With many apps on one droplet, memory pressure
otherwise looks like an unrelated failure.

Some images ship a static BusyBox `date` that ignores zoneinfo while the
app itself follows `TZ` (prometheus). Apps in `TZ_DATE_UNRELIABLE_APPS` still
need the right `TZ` env, but a wrong `date` offset only counts as na.

An app with no `TZ` on any container fails, unless it is exempt
(`TZ_EXEMPT_APPS` in `lib/platform.sh`): a database, or Authentik.
Authentik's server and worker omit `TZ` because a container timezone
breaks OAuth/SAML, and its Postgres stays on UTC. An app with no running
containers reports SKIP. Containers only pick up
a changed timezone when they are recreated, so use `--reinstall` after
changing `E2E_TIMEZONE` on a kept droplet.

Some apps call another app over HTTPS from inside the droplet, so staging
runs need workarounds:
* oauth2-proxy trusts the Let's Encrypt staging roots
  (`OAUTH2_PROXY_EXTRA_CA_CERT_URLS`).
* woodpecker sets `WOODPECKER_FORGEJO_SKIP_VERIFY`.
* The S3 consumers have none, so their checks fail on staging: test
  them with the production CA.

Switching an existing test from staging to production replaces the
staging wildcard cert automatically.

## Version changes and upgrade testing

An app's env file on the droplet is copied from `.env-dist` only once.
Before deciding an already-verified app can be skipped, the script
compares every image and version variable (`*IMAGE*`, `*VERSION*`,
`*_TAG*`) in each of the app's env files with `.env-dist`. If any differ,
it updates them and reinstalls the app. Traefik and acme-dns are synced the
same way. So a re-run picks up version bumps without `--reset-env`.

That makes an upgrade test possible:

```bash
d e2e make up config     # git ref: master
d e2e make up full       # install the released versions
d e2e make up config     # change the git ref to the branch under test
d e2e make up full       # bootstrap checks out the branch; changed apps upgrade in place
```

The second run upgrades each app on top of its existing data, as a real
user would.

## Notes and caveats

* The droplet firewall admits only `E2E_IP_SOURCERANGE` on the ports
  Traefik doesn't front: ssh, the acme-dns API, and host-published app
  ports (mosquitto 8883, nats 4222). 80/443 stay open; Traefik's
  ipallowlist limits each app.
* `--staging` (the default) uses the Let's Encrypt **staging** CA for
  the Traefik wildcard certificate, so verification accepts untrusted
  chains (it still requires the right subject and a STAGING issuer).
  A `--production` run is the true end-to-end proof: verification
  then requires a fully valid chain (curl without `-k`).
* acme-dns always fetches a **production** Let's Encrypt certificate
  for its own API endpoint, regardless of `--staging`. Let's Encrypt
  allows 5 duplicate certificates per exact name per week. A fresh
  provision therefore uses a new pronounceable subdomain (see above).
  Keeping the droplet reuses the name recorded in the state file, so
  resume does not request another certificate for a new label.
* The acme-dns registration account is stored in the acme-sh volume
  on the droplet, so `_acme-challenge` CNAMEs remain stable across
  re-runs. If you destroy the Traefik volumes, the next run
  re-registers and updates the CNAME automatically.
* Apps in the default set are "Tier A": a single `*_TRAEFIK_HOST`
  variable and a valid config straight from `.env-dist`. Apps that
  need more get per-app settings in `app_test_vars`, or a platform
  service (above).
* The first `make` invocations on the droplet are slow (image pulls,
  tooling); raise `--timeout` if a small droplet times out in `wait`.
* The droplet is provisioned with `_e2e/user_data_docker_debian.yaml`
  (Docker install plus a small sshd tweak). It disables OpenSSH 10's
  `PerSourcePenalties`, because the e2e flow connects repeatedly while
  the droplet is still booting and the sworkstation ssh's to itself on
  every docker call — both patterns otherwise trip the penalty and get
  connections reset. The droplet sits behind a DigitalOcean firewall,
  so the host-level penalty adds little.
