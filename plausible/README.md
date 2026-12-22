# Plausible

[Plausible](https://github.com/plausible/analytics) is a privacy
respecting website visitor analytics engine.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Config

Run `make config` and set the plausible domain name. You can choose to
allow or disallow registations, or to allow by invitation only.

Run `make install` to deploy.

Run `make open` to open the application URL in your browser.

Even if you disable registrations, you must still immediately register
the first account.

## Start the server

Once your `.env_${DOCKER_CONTEXT}_default` file is configured, start the
service:

```
make install
```

## Setup

Just navigate to the url and create your account.

Then follow the instructions for a new website and insert the snippet into your site.

## Backup

`backup-volume` runs a `backup-volume.archive-pre` command in the `db`
container that writes `plausible.dump` and `globals.sql` to the
`plausible_db_dump` volume. Include `plausible_db_dump` in `BACKUP_VOLUMES`
and do **not** include the raw `plausible_db` volume. Restore the Postgres
database with `psql -f globals.sql` followed by
`pg_restore -Fc -d plausible plausible.dump`. Restore into a new, empty
database: `pg_restore` into an existing one reports duplicate-object errors
(add `--clean --if-exists` to overwrite).

The ClickHouse event data is dumped by the `events_db` container into
`plausible_events_dump/plausible_events_db.zip` (server-side `BACKUP` to the
`backups` disk defined in `clickhouse/backups.xml`). Include
`plausible_events_dump` in `BACKUP_VOLUMES` and do **not** include the raw
`events_db` volume. `events_logs` is only logs.

ClickHouse refuses to restore over an existing database, and the app creates
`plausible_events_db` on startup, so stop `app` first and drop the database
before restoring:

```
docker compose stop app
docker compose exec events_db clickhouse-client --query "DROP DATABASE IF EXISTS plausible_events_db"
docker compose exec events_db clickhouse-client --query "RESTORE DATABASE plausible_events_db FROM Disk('backups', 'plausible_events_db.zip')"
docker compose start app
```

The dump volume must be mounted at `/dumps` and the same ClickHouse image is
required, because the `backups` disk is part of its configuration.
