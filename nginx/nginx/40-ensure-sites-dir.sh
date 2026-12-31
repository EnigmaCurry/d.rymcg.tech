#!/bin/sh
# Ensure the multi-site document root exists on volumes created before
# this directory was added to the image. Match ownership of /app so the
# sftp user (same UID as NGINX_OWNER_UID) can create site folders.
set -e
mkdir -p /app/sites
if [ -d /app ]; then
    owner=$(stat -c '%u:%g' /app)
    chown "$owner" /app/sites
fi
