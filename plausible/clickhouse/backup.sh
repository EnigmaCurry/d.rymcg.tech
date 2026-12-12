#!/bin/sh
set -e

## ClickHouse writes the backup on the server side, so this runs inside the
## events_db container. The backups disk is defined in backups.xml.
## Write to a temporary name first so a failed backup never replaces the
## previous good one.
rm -f /dumps/plausible_events_db.tmp.zip
clickhouse-client --query "BACKUP DATABASE plausible_events_db TO Disk('backups', 'plausible_events_db.tmp.zip')"
mv /dumps/plausible_events_db.tmp.zip /dumps/plausible_events_db.zip
