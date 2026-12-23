# Peertube

[Peertube](https://github.com/Chocobozzz/PeerTube) is a free, decentralized
and federated video platform developed as an alternative to other platforms
that centralize our data and attention, such as YouTube, Dailymotion or Vimeo.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

Peertube is a video streaming service, and while you don't need super beefy
hardware to run it, you do want hardware that can handle it. Read Peertube's
hardware recommendations [here](https://joinpeertube.org/faq#should-i-have-a-big-server-to-run-peertube).

Also, keep in mind that videos take up a lot of space. You may want to consider
increasing your host's storage or symlinking `/var/lib/docker/volumes/peertube_data/`
on the host to a mountpoint for external storage.

## Config

```
make config
```

This will ask you to enter the domain name to use.

To use Peertube's livestreaming, you have to enable either the RTMP or RTMPS
Traefik entrypoint.

### Postgres 18 volume layout

The postgres volume is mounted at `/var/lib/postgresql/data` and
`PGDATA` is pinned to that path. This works for new installs and for
volumes created before postgres 18.

If you already moved your volume to the postgres 18 native layout
(volume mounted at `/var/lib/postgresql`, cluster in `18/docker`),
postgres finds the `18` directory under `/var/lib/postgresql/data` and
fails with `initdb: error: directory "/var/lib/postgresql/data" exists
but is not empty`. You can fix this two ways:

 * Keep the layout and set these in your `.env_${DOCKER_CONTEXT}_${INSTANCE}` file:

   ```
   PEERTUBE_POSTGRES_DATA_MOUNT=/var/lib/postgresql
   PEERTUBE_POSTGRES_PGDATA=/var/lib/postgresql/18/docker
   ```

 * Or migrate the volume to the default layout. With the stack stopped
   (`make stop`), move the contents of `18/docker` up to the volume
   root:

   ```
   docker run --rm -v peertube_postgres:/v alpine sh -c \
     'cd /v && mv 18/docker/* . && rmdir 18/docker 18'
   ```

   Find the real volume name with `docker volume ls | grep postgres`
   (it depends on your instance name). Back up the volume first.

### Authentication and Authorization

See [AUTH.md](../AUTH.md) for information on adding external authentication on
top of your app.

## Install

```
make install
```

After installation, you can find the randomly-generated default password for
the admin user ("root") in the logs (`make logs service=peertube`). You should
change this password in the UI when you first login.

## Open

```
make open
```

This will automatically open the page in your web browser, and will
prefill the HTTP Basic Authentication password if you enabled it
(and chose to store it in `passwords.json`).

## Backups

`backup-volume` runs a `backup-volume.archive-pre` command in the
`postgres` container that writes `peertube.dump` and `globals.sql` to the
`peertube_postgres_dump` volume. Include `peertube_postgres_dump` in
`BACKUP_VOLUMES` and do **not** include the raw `peertube_postgres`
volume. Restore with `psql -f globals.sql` followed by
`pg_restore -Fc -d peertube peertube.dump`. Restore into a new, empty
database: `pg_restore` into an existing one reports duplicate-object errors
(add `--clean --if-exists` to overwrite).

## Destroy

```
make destroy
```

This completely removes the container and deletes all its volumes.
