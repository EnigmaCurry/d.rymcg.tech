# Invidious

[Invidious](https://github.com/iv-org/invidious) is an alternative front-end to
YouTube.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

```
make config
```

This will ask you to enter the domain name to use.
It automatically saves your responses into the configuration file
`.env_{INSTANCE}`.

If you are using ARM64, you must select the appropriate image:

```
make reconfigure var=INVIDIOUS_IMAGE=quay.io/invidious/invidious:latest-arm64
```

### Authentication and Authorization

See [AUTH.md](../AUTH.md) for information on adding external authentication on
top of your app.

```
make install
```

```
## Wait for all services to become HEALTH=healthy; Press Ctrl-C to quit watch
watch make status
```

```
make open
```

## Backups

`backup-volume` runs a `backup-volume.archive-pre` command in the
`postgres` container that writes `invidious.dump` and `globals.sql` to the
`invidious_database_dump` volume. Include `invidious_database_dump` in
`BACKUP_VOLUMES` and do **not** include the raw `invidious_database`
volume. Restore with `psql -f globals.sql` followed by
`pg_restore -Fc -d invidious invidious.dump`. Restore into a new, empty
database: `pg_restore` into an existing one reports duplicate-object errors
(add `--clean --if-exists` to overwrite).

## Notes on invidious

The default setting is for clients to stream videos directly from Google. If
this is not desired, make sure you set the setting in the client interface
called `Proxy videos`. Also see [invidious docs on
this](https://github.com/iv-org/documentation/blob/master/Always-use-%22local%22-to-proxy-video-through-the-server-without-creating-an-account.md).

You should create an invidious account and log into the app, in
addition to the HTTP basic auth password (if you enable HTTP basic
auth). If you don't create an account, and you don't login, your
settings (eg. `Proxy Videos`) are not saved!

Invidious
[suggests](https://docs.invidious.io/installation/#highly-recommended)
"because of various issues Invidious must be restarted often, at least
once a day, ideally every hour." The instance of Invidious that
d.rymcg.tech installs does not automatically restart - we leave this
to you to decide whether to do it and, if so, how to do it.
