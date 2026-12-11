# Plausible

[Plausible](https://github.com/plausible/analytics) is a privacy
respecting website visitor analytics engine.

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
and do **not** include the raw `plausible_db` volume. The ClickHouse event
data lives in the separate `events_db` and `events_logs` volumes. Restore the
database with `psql -f globals.sql` followed by
`pg_restore -Fc -d plausible plausible.dump`.
