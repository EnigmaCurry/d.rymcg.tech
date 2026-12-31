# Nginx

This project contains the [nginx](https://hub.docker.com/_/nginx)
webserver and optional profiles for running PHP scripts with
[php-fpm](https://hub.docker.com/r/bitnami/php-fpm) and optional
postgres database.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Config

```
make config
```
The [default configuration](.env-dist) disables PHP
(`NGINX_DOCKER_COMPOSE_PROFILES=nginx`), and so by default it is
essentially just a static file server.

`make config` asks which profiles to enable. When PHP is off, it also
asks whether this instance should serve a single static site
(`NGINX_TEMPLATE=default.template.conf`) or many static sites, one
folder per subdomain (`NGINX_TEMPLATE=multi-site.template.conf`). See
[Multi-site mode](#multi-site-mode).

The config tool automatically enables or disables the optional
profiles for PHP and PostgreSQL, based on your preferences. To
configure them manually, set the variables in the config file
(`.env_{DOCKER_CONTEXT}_{INSTANCE}`):

 * `NGINX_DOCKER_COMPOSE_PROFILES` is a comma separated list of profile
   names to enable. These profiles choose the optional features to
   enable. By default, only the `nginx` profile is enabled, so only
   nginx is started. Set `NGINX_DOCKER_COMPOSE_PROFILES=nginx,php-fpm` to
   enable nginx and PHP. Set
   `NGINX_DOCKER_COMPOSE_PROFILES=nginx,php-fpm,postgres` to enable nginx,
   php, and postgres. The following optional profiles are provided:
   
   * `nginx` the base Nginx service container (required; do not remove
     this one.)
   * `php-fpm` Enables the PHP service container.
   * `postgres` Enables the Postgres Database container.

 * Set `NGINX_TEMPLATE=php-fpm.template.conf`. This sets the nginx
   template that loads the PHP config.
 * Set `NGINX_TEMPLATE=multi-site.template.conf` to host many static
   sites from one instance. `NGINX_TRAEFIK_HOST` is then the base
   domain. See [Multi-site mode](#multi-site-mode).
 * For production, set `NGINX_DEBUG_MODE=false` and for development mode set
   `NGINX_DEBUG_MODE=true`. This will enable printing error tracebacks in
   the browser.

## Multi-site mode

Multi-site mode lets one nginx instance host any number of static
websites. Each site is a folder in the nginx files volume and is
served at the root of its own subdomain:

| Folder in the volume | Public URL |
| --- | --- |
| `/app/sites/blog/` | `https://blog.sites.example.com/` |
| `/app/sites/docs/` | `https://docs.sites.example.com/` |

`blog.sites.example.com/` serves `/app/sites/blog/index.html`. Sites
are not mounted under a sub-path.

Adding a site is: create a folder named after the site and upload
files. The new host is live immediately. nginx does not need a reload,
and you do not need to run `make config`, `make install`, or change
Traefik. Deleting a site is deleting that folder.

Unknown hosts, missing folders, nested names such as
`a.b.sites.example.com`, and names outside `[a-z0-9-]+` return 404.
The Host header is never used as a filesystem path unless it matches
that name pattern, so it cannot be used for path traversal.

### Setup

1. Run `make config`. Leave the `php-fpm` profile off, choose
   `multi-site.template.conf`, and set `NGINX_TRAEFIK_HOST` to the
   base domain (for example `sites.example.com`).
2. Create the DNS and TLS records described below. Traefik must
   already be using a DNS-01 challenge (Acme.sh + ACME-DNS, or
   Traefik builtin ACME with `TRAEFIK_ACME_CHALLENGE=dns`). TLS-ALPN-01
   cannot issue a wildcard certificate.
3. Run `make install`.

Traefik routes every one-label subdomain of the base domain to this
nginx container:

```
Host(`*.sites.example.com`)
```

nginx then serves only names matching `[a-z0-9-]+`. The apex
`sites.example.com` is not served.

### DNS

Create a wildcard record that points every site hostname at this
server, for example:

```
*.sites.example.com.   A   123.123.123.123
```

A wildcard certificate does not cover the apex, and multi-site mode
does not serve the apex, so an A record for `sites.example.com` is
optional.

If you use Acme.sh + ACME-DNS, also create the `_acme-challenge`
CNAME that `make acme-sh-register` prints after you add the
certificate. See [traefik/README.md](../traefik/README.md).

### Wildcard TLS certificate

d.rymcg.tech applications do not request their own certificates.
Traefik serves the certificates listed in `TRAEFIK_ACME_CERT_DOMAINS`
on the entrypoint. Site hostnames are not known in advance, so add a
wildcard certificate for `*.<base-domain>` (for example
`*.sites.example.com`) before clients visit a site.

A wildcard for the context root (`*.example.com`) does **not** cover
`blog.sites.example.com`. The certificate name must be
`*.sites.example.com`.

Wildcard certificates require a DNS-01 challenge:

 * **Acme.sh + ACME-DNS** (recommended): DNS-01 is the only challenge
   this method uses, so wildcards work. After adding the cert, run
   `(Re-)Register acme-dns CNAME records for all certs` and create
   the printed CNAME.
 * **Traefik builtin ACME + DNS-01**: set `TRAEFIK_ACME_CHALLENGE=dns`
   and the DNS provider credentials in the Traefik env file.
 * **Traefik builtin ACME + TLS-ALPN-01**: this cannot issue
   wildcards. Switch Traefik to one of the DNS-01 methods above.

In the Traefik directory:

```
make certs
```

Create a certificate whose main name (or a SAN) is
`*.sites.example.com`. Then reinstall Traefik:

```
make install
```

Until that certificate is installed, browsers will see Traefik's
self-signed default certificate for the new hostnames.

### Manage sites over sftp

The files live in the Docker volume `nginx_files` (or
`nginx_<instance>_files` for a named instance). Mount that volume
into the [sftp](../sftp) app so an sftp user can create and delete
site folders.

The sftp account UID must match `NGINX_OWNER_UID` (default `54321`)
so files the sftp user writes are readable by nginx.

1. Install nginx first so the volume exists (`make install` in this
   directory).
2. In the `sftp` directory, set the user UID and mount the volume.
   Replace `ryan` with the sftp username you want:

```
make reconfigure var=SFTP_USERS=ryan:54321
make reconfigure var=SFTP_VOLUMES=nginx_files:ryan:web
make install
```

`SFTP_VOLUMES` is a comma-separated list of `volume:user:mount`
tuples. After install, that user sees the nginx volume at `/web`.
Site folders go in `/web/sites/<name>/`. Optional password files go
in `/web/auth/<name>.htpasswd`.

3. Add your SSH key (`make ssh-copy-id user=ryan` in the sftp
   directory) and connect (`make open` in the sftp directory, or
   `sftp -P 2223 ryan@<host>`).

Add a site:

```
sftp> mkdir /web/sites/blog
sftp> put index.html /web/sites/blog/index.html
```

Then open `https://blog.sites.example.com/`. No nginx reload is
required.

Remove a site by deleting its folder (`rm -r /web/sites/blog` from
sftp, or the equivalent in an sftp client).

Keep directories executable/readable (`755`) and files readable
(`644`) so nginx can serve them.

### Optional per-site basic auth

A site is public unless `/app/auth/<name>.htpasswd` exists. Create
that file to require HTTP basic auth; delete it to make the site
public again. No nginx reload is needed. The password file lives
outside the site root, so an `rsync --delete` deploy of the site
folder cannot wipe it and nginx will never serve it.

Generate a hash on your workstation. The nginx image accepts
SHA-256, SHA-512, apr1, and bcrypt crypt hashes. `openssl passwd -5`
writes a SHA-256 hash:

```
hash=$(openssl passwd -5)
printf 'alice:%s\n' "$hash" > blog.htpasswd
```

If you have `htpasswd` from apache2-utils, bcrypt works too:

```
htpasswd -nbB alice 'a-password' > blog.htpasswd
```

Upload the file over sftp (the volume is mounted at `/web`):

```
sftp> mkdir /web/auth
sftp> put blog.htpasswd /web/auth/blog.htpasswd
```

`https://blog.sites.example.com/` then returns 401 until the client
sends a matching username and password. Other sites stay public
unless they have their own `/web/auth/<name>.htpasswd` file.

The htpasswd file must be readable by nginx (`644`).

## Install


```
make install
```

```
make open
```

## Redis

Redis is automatically activated along when the `php-fpm` profile is
selected. Redis is setup to save the PHP session info by default.

Redis requires the sysctl setting `vm.overcommit_memory=1`, which must
be set *on the Docker host*:

```
# Run this on the Docker host to enable overcommit_memory:
echo "vm.overcommit_memory=1" | sudo tee -a /etc/sysctl.conf
sudo sysctl -p
```

Without this setting, you may see the warning message in the logs:

```
WARNING Memory overcommit must be enabled! Without it, a background save or 
replication may fail under low memory condition. Being disabled, it can can
also cause failures without low memory condition, see
https://github.com/jemalloc/jemalloc/issues/1328. 
```

## Backups

The `postgres` service (enabled by the `postgres` profile) now keeps its data
in the named `nginx_postgres` volume, so it survives container recreation.
`backup-volume` runs a `backup-volume.archive-pre` command in that container
that writes `nginx.dump` and `globals.sql` to the `nginx_postgres_dump` volume.
Include `nginx_postgres_dump` in `BACKUP_VOLUMES` and do **not** include the
raw `nginx_postgres` volume. Restore with `psql -f globals.sql` followed by
`pg_restore -Fc -d <db> nginx.dump`.

**Upgrade note:** previously `postgres` had no volume declaration, so its data
lived in an anonymous volume. That data is not moved automatically: when you
next run `make install`, the service starts with a new empty
`nginx_postgres` volume and the old data is left behind (detached, not
deleted). If you already run the `postgres` profile, copy the old data
**before** running `make install`:

```
## nginx-postgres-1 is the default instance; use <compose project>-postgres-1
## otherwise.
old=$(docker inspect nginx-postgres-1 --format '{{range .Mounts}}{{if eq .Destination "/var/lib/postgresql/data"}}{{.Name}}{{end}}{{end}}')
docker run --rm -v "$old":/from -v nginx_postgres:/to postgres:16-alpine sh -c 'cp -a /from/. /to/'
```

The container and target volume names above assume the default instance: use
`<compose project>-postgres-1` and `<compose project>_postgres` otherwise. If
you already ran `make install` before reading this, the old anonymous volume
still exists; find it with `docker volume ls` and use it as `old` above. If
you have no existing Postgres data for nginx, ignore this note.

