# Backup-Volume

[backup-volume](https://github.com/EnigmaCurry/backup-volume) is a
lightweight backup solution for Docker volumes. It can backup and
upload your archives to an offsite S3 storage provider. It can
coordinate automatic shutdown of containers before backups take place
and restarting them after the backup is done.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

> **ℹ️ Info:** backup-volume is designed to be simple to use,
> especially at the time when you need to restore a volume from
> backup. Each backup iteration is a full complete backup contained in
> a compressed `backup-XXXX.tar.gz` file and then copied to your
> offsite S3 storage provider. *There is no incremental backup
> feature*! All of the files are duplicated into each backup
> everytime. Automatic pruning of old backups can save some space, but
> the space and time efficiency of this style of backup is diminished
> compared to an incremental backup process like
> [restic](https://restic.net/). backup-volume is probably not the
> right solution for backup of large datasets like photos and videos,
> however it is still very useful for backing up smaller volumes. The
> feature that lets you shutdown containers before backup starts,
> creates a safe and *generic* way of backing up any container volume.
>
> A future version (in development) will need to address the
> incremental backup situation by replacing the existing backup
> procedure with restic.

## Prepare an S3 bucket offsite

You may use your own [minio](../minio) service (preferably installed
on a separate server), or any third party offsite provider (AWS,
DigitalOcean, Wasabi, etc.) You will need the following information:

 * S3 Endpoint domain. e.g., `s3.example.com`.
 * S3 bucket name. e.g., `test`
 * S3 access key id. e.g., `test`.
 * S3 secret key. e.g., `xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`.

## Configure 

```
# configures the default backup instance:
make config
```

Select multiple existing volumes to backup together:

```stdout
? Select all the volumes to backup
> [x] test1_data
  [ ] forgejo_data
  [x] icecast_config
  [ ] icecast_logs
  [ ] mosquitto_mosquitto
  [ ] traefik_geoip_database
v [ ] traefik_traefik
```

Choose the schedule in [cron
format](https://github.com/EnigmaCurry/d.rymcg.tech/blob/73648904e5a954e17077368c299a23a19947ab16/backup-volume/.env-dist#L23-L59):


```stdout
BACKUP_CRON_EXPRESSION: Enter the cron expression (eg. @daily)
: @daily
```

The cron expression is interpreted in the container's timezone:
`BACKUP_TIMEZONE` if it is set, otherwise `DEFAULT_TIMEZONE` from the
root `.env_{CONTEXT}` file. `make config` does not ask for it, so to
run the schedule in a different timezone than the context default,
set it directly:

```
make reconfigure var=BACKUP_TIMEZONE=America/New_York
```

> **⚠️ Upgrade note:** before `TZ` was honored, the schedule ran in UTC.
> If your `DEFAULT_TIMEZONE` is not UTC, the next `make install` moves
> the schedule (and the `%Y-%m-%dT%H-%M-%S` timestamps in
> `BACKUP_FILENAME`) to the context timezone. Adjust
> `BACKUP_CRON_EXPRESSION` if it was picked for UTC.

Choose the retention length (number of days) to keep backup archives
before automatic pruning happens:

```stdout
BACKUP_RETENTION_DAYS: Rotate backups older than how many days? (eg. 30)
: 30
```

The archive is staged as a tar file in `/tmp` inside the container
before it is uploaded, which by default is the container's writable
layer on the Docker data root disk. If that disk does not have room for
the whole archive, enter the absolute path of a directory on the Docker
host to bind-mount at `/tmp` for staging instead. Leave it blank to use
the container's own `/tmp`.

The archive is compressed as it is written (`BACKUP_COMPRESSION`,
default `gz`). If you encrypt the backup, allow twice the archive size,
because the plain and the encrypted archive are both kept until the
backup finishes. `BACKUP_FROM_SNAPSHOT=true` also needs room for an
uncompressed copy of the sources.

```stdout
BACKUP_TMP_HOST_PATH: Enter an absolute host directory to use for staging (blank to use the container's own /tmp)
:
```

The staging directory must already exist on the Docker host, on the
mounted disk. `make install` refuses to start the container if the
directory does not exist; the short mount syntax would let Docker create
it on the root disk instead. A directory that exists but whose disk is
not mounted cannot be detected, so check it yourself on the Docker host:

```
df -h /path/to/staging
```

Create it root-owned and private, and use one directory per instance.
The archive is plaintext until it is encrypted, and is written `0644`:

```
install -d -m 0700 -o root -g root /path/to/staging
```

Every container stages inside its own `/tmp`, so instances that share one
host directory share `/tmp` as well. With `BACKUP_FROM_SNAPSHOT=true` both
use the fixed path `/tmp/backup`, and each run deletes it when it
finishes, so concurrent runs can corrupt each other. A partial archive
left behind by an interrupted run stays in the directory: the file name
has a timestamp, so a later run won't reuse it, but it uses space until
you delete it.

You can choose any of the supported storage mechanisms. For demo
purposes, choose S3:

```stdout
> Which remote storage do you want to use? s3

BACKUP_AWS_ENDPOINT: Enter the S3 endpoint (e.g., s3.example.com)
: s3.d.example.com
BACKUP_AWS_S3_BUCKET_NAME: Enter the S3 bucket name (e.g., my-bucket)
: backup-test-1
BACKUP_AWS_ACCESS_KEY_ID: Enter the S3 access key id (e.g., my-access-key)
: backup-test-1
BACKUP_AWS_SECRET_ACCESS_KEY: Enter the S3 secret access key
: OEuL3lMSdvdoFyVjEQTM4Trj/7VhHq7Q7cOFEpQPuxMHxsTVK3Hxne7st6Ty
BACKUP_AWS_S3_PATH: Choose a directory inside the bucket (blank for root)
: 
```

You may optionally preserve an additional copy of the archive in a
local volume:

```
> Do you want to keep a local backup in addition to the remote one? No
```

## Database volumes

Projects in this repository that use a database create a consistent logical
dump before the archive is taken, and put it in a separate named volume. A
container label, `backup-volume.archive-pre`, runs the dump into that volume,
so live database files never need to be tarred.

When selecting volumes, include the project's dump volume in
`BACKUP_VOLUMES` and do **not** include its raw database data volume. Raw
database files are not safe to copy while the database is running.

The database containers are not labeled `backup-volume.stop-during-backup`:
the dump is taken while they keep running, so a backup no longer bounces
them. Containers whose raw file data still needs a quiescent copy (application
volumes, and the SQLite apps below) are still stopped during a backup.

Volume names in the tables below are for the default instance. A non-default
instance inserts `_<instance>` after the project name. For example, the
wordpress `db_dump` volume is `wordpress_db_dump` for `default` and
`wordpress_<instance>_db_dump` otherwise.

`archive-pre` runs the command as the container's default user. Some services
run as a non-root UID (for example `bitmagnet` with an external volume), which
cannot write a freshly created, root-owned dump volume; set
`backup-volume.archive-pre.user=root` on those containers.

### Postgres

| Project | Dump volume |
|---|---|
| authentik | `authentik_database_dump` |
| bitmagnet | `bitmagnet_postgres_dump` |
| commentario | `commentario_database_dump` |
| immich | `immich_database_dump` |
| invidious | `invidious_database_dump` |
| lemmy | `lemmy_lemmy-postgres-dump` |
| nextcloud | `nextcloud_postgres_dump` |
| nginx | `nginx_postgres_dump` |
| peertube | `peertube_postgres_dump` |
| pl-mail | `pl-mail_database_dump` |
| plausible | `plausible_db_dump` |
| postgresql | `postgresql_data_dump` |
| redmine | `redmine_database_dump` |

### MariaDB / MySQL

| Project | Dump volume |
|---|---|
| wordpress | `wordpress_db_dump` |
| yourls | `yourls_mysql_dump` |
| piwigo | `piwigo_mariadb_dump` |
| photoprism | `photoprism_photoprism-mariadb-dump` |

The dump file is `<project>.sql.gz`. Never include the raw data volume
(`db_data`, `mysql_data`, or `mariadb` in the project's compose file).

### ClickHouse

`plausible` writes a native ClickHouse archive of the events database to
`plausible_events_dump/plausible_events_db.zip`. Include
`plausible_events_dump` and do **not** include the raw `events_db` volume.
`events_logs` contains only logs.

### SQLite

SQLite apps do not use dump volumes. A cleanly stopped SQLite app has a
static database file, so keep `backup-volume.stop-during-backup=true` on the
app and include its raw data volume in `BACKUP_VOLUMES`. Most app images do
not contain the `sqlite3` CLI, so a portable hot backup is not possible.

Current SQLite apps: `actual`, `archivebox`, `audiobookshelf`, `baikal`,
`forgejo`, `freshrss`, `grimoire`, `homelable`, `ntfy-sh`, `open-webui`,
`speedtest-tracker`, `trilium`, `uptime-kuma`, `vaultwarden`, plus the
repo-only `acme-dns`, `bifrost`, `calibre`, `grocy`, `maubot`, `soju`, and
`thelounge`.

### Redis / Valkey

Redis and Valkey volumes are caches and are excluded (`peertube`, `searxng`,
and `nginx`; `nextcloud` and `immich` have no persistent Redis volume). If a
specific cache must survive, snapshot it with `redis-cli --rdb` and treat that
as the dump.

### Non-SQL stores

`filebrowser` (bbolt), `syncthing` (LevelDB), `openbao` (Raft), `nats`
(JetStream), `prometheus` (TSDB), `minio` (object storage), `pl-mail` Mercure
(bbolt), `smokeping` (RRD), `tuwunel` (RocksDB), `photostructure` (host bind),
and `cryptpad` (files) are out of scope for dump volumes. Stop them and copy
the files, or use the application's native snapshot.

The dump volume is created when the project is installed. If you add it to
`BACKUP_VOLUMES` before installing that project, create it first
(`docker volume create <name>`), because backup-volume mounts its volumes as
external and refuses to start when one is missing.

> **Note:** `archive-pre` commands are not scoped by `BACKUP_VOLUMES`.
> Every backup run executes every `archive-pre` label on the host, even if
> that project's dump volume is not in the current backup set. To limit
> commands to a particular backup instance, set `BACKUP_EXEC_LABEL` here and
> add a matching `backup-volume.exec-label` label to the containers.

> **Note:** `archive-pre` can only run inside a running container. If the
> database container is down when the backup runs, no new dump is written and
> the previous dump (or an empty volume) is archived.

The dumps are plaintext. Postgres dumps include role password hashes; use
`BACKUP_GPG_*` if backups leave your control.

Restoring a dump volume only restores the files; follow the project's README
for the database restore command (for example `pg_restore` or `mariadb`).

## Notifications

`make config` can send notifications when a backup run finishes, by
email or webhook. For email:

 * The sender defaults to this instance's address on `ROOT_DOMAIN`
   (`instance@example.com`) and the recipient to `recipient@example.com`,
   unless `BACKUP_NOTIFICATION_URLS` already contains addresses, in which
   case those are offered instead.
 * Separate multiple recipients with commas.
 * If `BACKUP_NOTIFICATION_USE_POSTFIX_RELAY=true`, the bundled
   [postfix-relay](../postfix-relay) is used: the SMTP host is forced to
   the relay container and STARTTLS is disabled, because the relay uses a
   self-signed certificate.
 * Otherwise `make config` asks for the SMTP host, port and whether to use
   STARTTLS. The values already in `BACKUP_NOTIFICATION_URLS` are offered
   as defaults. A username and password in the URL, and other query
   parameters such as `subject`, are preserved when the URL is rewritten.

Notifications are sent only when a backup fails, by default. To also
receive one after every successful run, set `BACKUP_NOTIFICATION_LEVEL`:

```
make reconfigure var=BACKUP_NOTIFICATION_LEVEL=info
```

## Interrupted backups

When a backup stops labeled containers (`backup-volume.stop-during-backup`),
it records them in a state file before stopping them. If the backup is
interrupted hard (OOM kill, host reboot, Docker daemon restart) before it can
restart them, the next start of the backup container reads that record and
restarts anything that is still stopped. This always runs; there is no
setting to enable it. A graceful `docker stop` of the backup container does
not need it: the running backup restarts the containers before exiting.

The record lives in the `state` volume mounted at `/var/lib/backup-volume`,
so it survives recreation of the backup container (`make install`,
`docker compose up -d`). Each instance has its own state volume.

If the backup container itself is stopped and never started again, nothing
can restart the labeled containers from inside it. Start them manually:

```
docker ps -a --filter label=backup-volume.stop-during-backup=true --filter status=exited
docker start <id>
```

## Waiting for restarted containers

When a backup stops labeled containers, it restarts them before copying the
archive to storage. Some services need time after starting before they can
serve requests. If a labeled container defines a Docker healthcheck,
`backup-volume` waits for it to report `healthy` before starting the copy
phase, up to `BACKUP_RESTART_READY_TIMEOUT` (default `2m`; set `0s` to
disable the wait). On timeout it logs which containers are not ready and
continues, so an unrelated unhealthy service does not discard the archive.

Containers without a healthcheck are only waited on until Docker reports them
running. Give a local service that is also a backup destination a readiness
healthcheck. The `minio` service uses `/minio/health/ready`, so a backup that
stops and restarts MinIO waits for it to become ready before uploading.

```
make reconfigure var=BACKUP_RESTART_READY_TIMEOUT=2m
```

## Logging

`BACKUP_LOG_LEVEL` sets the verbosity of the backup container: `debug`,
`info`, `warn` or `error` (default `info`). At `info` the container logs
when each phase starts (collecting files, creating the archive,
encrypting, uploading to each storage backend, pruning, and cleanup), and
logs archive progress every 10 seconds with the completed and total file
counts, so a long backup does not look hung. There are no per-file logs.

To make the log quieter, or to keep only warnings and errors:

```
make reconfigure var=BACKUP_LOG_LEVEL=warn
```

## Install

```
# installs the default backup instance:
make install
```

## Instances

All selections will backup to the same archive on the same schedule.
To back up different volumes on a different schedule, you should
create more than one instance and therby create separate configs:

```
# Creates a new backup instance named test:
make instance instance=test
make install instance=test
```

## Verify backup schedule

```
make logs
```

```stdout
backup-1  | 2024-10-16T02:37:00.263838944Z time=2024-10-16T02:37:00.262Z level=INFO msg="Successfully scheduled backup from environment with expression @daily"
backup-1  | 2024-10-16T02:37:00.266773318Z time=2024-10-16T02:37:00.266Z level=INFO msg="The backup will start at 12:00 AM"
````

## Restoring volumes from a backup

Each backup is self-contained in a `backup-{DATE}.tar.gz` file. Follow the [restoration procedure](https://offen.github.io/docker-volume-backup/how-tos/restore-volumes-from-backup.html) to extract it under `/var/lib/docker/volumes/`.
