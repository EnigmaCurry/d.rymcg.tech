# Lemmy

[Lemmy](https://github.com/LemmyNet/lemmy) is a link aggregator and forum
for the fediverse.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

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

## Images (pict-rs)

Lemmy stores and serves images with [pict-rs](https://git.asonix.dog/asonix/pict-rs),
which runs as the `pictrs` container.

### How remote images are handled

`LEMMY_PICTRS_IMAGE_MODE` controls what happens to images hosted on other
servers (post link previews, and images embedded in post/comment text):

| Value | Behaviour |
| --- | --- |
| `None` | Remote images are left alone. They load in the viewer's browser directly from the remote server, and link posts get no locally stored thumbnail. Least bandwidth and storage use. |
| `StoreLinkPreviews` (default) | Lemmy downloads and stores a thumbnail for each external link post in pict-rs. Images embedded in post/comment text still load directly from the remote server. |
| `ProxyAllImages` | Every remote image, including images embedded in text, is rewritten to `/api/v3/image_proxy` and cached by pict-rs. The viewer's browser never contacts the remote server, which improves privacy (the remote server doesn't learn your users' IP addresses) and reduces load on other instances. Costs more local bandwidth and disk space, and requires pict-rs 0.5 or newer. |

`make config` asks which mode to use. To change it later:

```
make reconfigure var=LEMMY_PICTRS_IMAGE_MODE=ProxyAllImages
make install
```

### Bypass list

`LEMMY_PICTRS_PROXY_BYPASS_DOMAINS` is a comma-separated list of hosts that
are loaded directly by the viewer's browser instead of being proxied; it only
matters in `ProxyAllImages` mode. The default is `i.imgur.com`, because imgur
rate-limits (and eventually blocks) servers that proxy too much of its
content.

This list is always written to Lemmy's config, so it **replaces** Lemmy's
built-in default rather than adding to it. A blank value means an empty list:
every host, including imgur, is proxied.

### Cache retention

pict-rs prunes its cache automatically. Retention is measured from the **last
access**, not from when an image was downloaded, and it only applies to media
that can be re-created:

* `LEMMY_PICTRS_RETENTION_PROXY` (default `31d`): images proxied from other
  servers. If one is pruned it is simply re-fetched the next time it is
  requested.
* `LEMMY_PICTRS_RETENTION_VARIANTS` (default `7d`): resized/processed variants
  generated from local uploads. These are regenerated on demand.

Units are `m` (minutes), `h` (hours), `d` (days) and `y` (years). Uploaded
originals, and the thumbnails Lemmy stores for link previews, are not subject
to retention and are never pruned.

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
