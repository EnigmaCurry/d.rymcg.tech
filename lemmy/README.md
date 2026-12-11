# Lemmy

[Lemmy](https://github.com/LemmyNet/lemmy) is a link aggregator and forum
for the fediverse.

## Config

```
make config
```

This will ask you to enter the domain name to use.
It automatically saves your responses into the configuration file
`.env_{INSTANCE}`.

### Authentication and Authorization

See [AUTH.md](../AUTH.md) for information on adding external authentication on
top of your app.

*NOTE:*
If you turn on the Traefik auth middlewares, Lemmy cannot federate
properly (not even to pull from other instances). However, with auth
turned on, the app will still work as a fully private instance.

If you wish to be able to pull posts from other instances, make sure
you select `No` when asked if you wish to turn on authentication.

## Install

```
make install
```

## Open

```
make open
```

This will automatically open the page in your web browser, and will
prefill the HTTP Basic Authentication password if you enabled it (and chose
to store it in `passwords.json`).

## Backups

`backup-volume` runs a `backup-volume.archive-pre` command inside the
`postgres` container that writes a logical database dump to the
`lemmy-postgres-dump` volume (`lemmy.dump` and `globals.sql`). Add
`lemmy_lemmy-postgres-dump` to `BACKUP_VOLUMES` in `backup-volume`, and
do **not** add `lemmy_lemmy-postgres` (`PGDATA` cannot be copied safely
while Postgres is running).

To restore, load the roles and then the dump:
```
psql -U lemmy -d postgres -f globals.sql
pg_restore -U lemmy -d lemmy --no-owner --no-privileges lemmy.dump
```
Restore into a new, empty database: `pg_restore` into an existing one reports
duplicate-object errors (add `--clean --if-exists` to overwrite).

## Destroy

```
make destroy
```

This completely removes the container and all its
volumes.
