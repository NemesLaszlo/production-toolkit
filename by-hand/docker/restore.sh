#!/usr/bin/env bash
# Puts the files of a backup back into the volume of a Compose project. What is in the volume now is kept in an archive first.
#
#   sudo restore.sh FOLDER VOLUME ARCHIVE
#   sudo restore.sh /opt/my-app my-app_data /var/backups/my-app/data-2026-12-26-030000.tar.gz
#
# The application is stopped meanwhile. The archive with the old files gets a place next to ARCHIVE, and nothing deletes it.
# Exit code: 0 done, 1 failed after the application was stopped, 2 nothing was changed.
set -euo pipefail

fail() { echo "ERROR: $1" >&2; exit 2; }

[ "$#" -eq 3 ] || fail "This needs the folder of the application, the volume and the archive."
FILE=${1%/}/compose.yaml VOLUME=$2 ARCHIVE=$3
[ "$(id -u)" -eq 0 ] || fail "This needs root. Run it with sudo."
[ -f "$FILE" ] || fail "There is no $FILE."
[ -f "$ARCHIVE" ] || fail "There is no $ARCHIVE."
tar -tzf "$ARCHIVE" > /dev/null || fail "$ARCHIVE is not complete."
docker volume inspect "$VOLUME" > /dev/null || fail "There is no volume $VOLUME."

docker image inspect alpine:3.25 > /dev/null 2>&1 || docker pull -q alpine:3.25 > /dev/null || fail "alpine:3.25, which copies the files, could not be downloaded."

compose() { docker compose -f "$FILE" "$@"; }
in_volume() { docker run --rm -i --network none -v "$VOLUME:/data" alpine:3.25 "$@"; }

# A typing error could name the volume of another application that runs.
own=$(compose ps -q) || fail "Docker Compose does not accept $FILE."
for container in $(docker ps -q --no-trunc --filter "volume=$VOLUME"); do
    grep -qx "$container" <<< "$own" || fail "Another container uses $VOLUME: $(docker inspect -f '{{.Name}}' "$container")"
done

# The connection may be lost now: this goes on until the application runs again.
trap '' HUP PIPE
umask 077
BEFORE=$(dirname "$ARCHIVE")/before-restore-$(date +%F-%H%M%S).tar.gz
STATE="Nothing was replaced. Start the application again: sudo docker compose -f $FILE up -d"
LOG=$(mktemp) || fail "No temporary file could be created. Is the disk full?"
# shellcheck disable=SC2329 # the trap below calls it
on_exit() {
    local status=$?
    set +e
    if [ "$status" -ne 0 ]; then
        tail -n 20 "$LOG" >&2
        echo "ERROR: It did not work. $STATE" >&2
        status=1
    fi
    rm -f "$LOG"
    exit "$status"
}
trap on_exit EXIT
# Docker ends when it cannot write its messages, so they go into a file.
compose stop > "$LOG" 2>&1
in_volume tar -czf - -C /data . > "$BEFORE"
gzip -t "$BEFORE"
STATE="The application is stopped, and the volume is not complete. The files from before are in $BEFORE"
in_volume sh -ec 'find /data -mindepth 1 -delete; tar -xzf - -C /data' < "$ARCHIVE"
STATE="The files are back, but the application does not get healthy: sudo docker compose -f $FILE logs. The files from before are in $BEFORE"
compose up --detach --wait --wait-timeout 60 > "$LOG" 2>&1
echo "The files of $ARCHIVE are back. What was there before: $BEFORE" || true
