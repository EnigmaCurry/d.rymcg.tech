#!/usr/bin/env bash

# qbittorrent-wrapper – watches ${CONFIG_DIR}/qBittorrent/categories.json
# and restarts the supervised qBittorrent service when it changes.
#
# The base image (linuxserver/qbittorrent) already runs qbittorrent-nox as a
# supervised s6 service (svc-qbittorrent) under the PUID/PGID user. This
# wrapper must NOT start a second instance: an extra copy would run as root
# (ignoring PUID/PGID), fail to bind the WebUI port, and could leave
# root-owned files in the shared download directory.

set -euo pipefail

# Configurable locations
CONFIG_DIR="/config"
CATS_FILE="${CONFIG_DIR}/qBittorrent/categories.json"
HASH_FILE="${CONFIG_DIR}/.config_hash"

# The s6 service that supervises qBittorrent in the base image:
QBITTORRENT_SERVICE="/run/service/svc-qbittorrent"

# Helper: compute MD5
hash_file() {
    md5sum "$1" | cut -d' ' -f1;
}

# Record the current hash on first start (so we only react on real
# changes, not on the initial file being present)
init_hash() {
    if [[ -f "$HASH_FILE" ]]; then
        STORED_HASH=$(cat "$HASH_FILE")
    else
        STORED_HASH=""
    fi
}

# Graceful restart of the supervised qBittorrent service.
# s6 restarts it as the PUID/PGID user, so we never spawn a root copy.
restart_qbittorrent() {
    echo "[wrapper] Restarting qBittorrent service (${QBITTORRENT_SERVICE})..."
    if ! s6-svc -r "${QBITTORRENT_SERVICE}"; then
        echo "[wrapper] WARNING: failed to signal ${QBITTORRENT_SERVICE}" >&2
    fi
}

# Background watcher restarts qBittorrent on inotify events.
watcher() {
    echo "[watcher] Watching ${CATS_FILE}"
    while true; do
        # Wait for any write/rename/delete that indicates the file changed.
        # `-e close_write,moved_to,delete_self,delete` covers most editors.
        inotifywait -e close_write -e moved_to -e delete_self -e delete "${CATS_FILE}" >/dev/null 2>&1 || true

        # If the file disappeared, treat it as a change.
        if [[ -f "${CATS_FILE}" ]]; then
            CURRENT_HASH=$(hash_file "${CATS_FILE}")
        else
            CURRENT_HASH="__MISSING__"
        fi

        if [[ "${CURRENT_HASH}" != "${STORED_HASH}" ]]; then
            echo "[watcher] Detected change in categories.json"
            echo "${CURRENT_HASH}" > "${HASH_FILE}"
            STORED_HASH="${CURRENT_HASH}"
            restart_qbittorrent
        fi
    done
}

main() {
    init_hash

    # Run the watcher in the background.
    watcher &

    # qBittorrent itself is supervised by s6, so there is no child process of
    # our own to wait on. Keep the container's main process alive; Docker
    # sends SIGTERM/INT to this script, which tears down the container.
    wait "$!"
}

main "$@"
