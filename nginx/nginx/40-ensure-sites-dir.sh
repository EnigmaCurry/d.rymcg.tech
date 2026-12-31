#!/bin/sh
# Ensure the multi-site document root and auth directory exist on
# volumes created before these directories were added to the image.
# Match ownership of /app so the sftp user (same UID as
# NGINX_OWNER_UID) can create site folders and password files.
set -e
mkdir -p /app/sites /app/auth
if [ -d /app ]; then
    owner=$(stat -c '%u:%g' /app)
    chown "$owner" /app/sites /app/auth
fi
