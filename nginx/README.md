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
(`NGINX_DOCKER_COMPOSE_PROFILES=` blank), and so by default it is
essentially just a static file server.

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
 * For production, set `NGINX_DEBUG_MODE=false` and for development mode set
   `NGINX_DEBUG_MODE=true`. This will enable printing error tracebacks in
   the browser.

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

