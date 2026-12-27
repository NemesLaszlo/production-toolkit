#!/usr/bin/env bash
# Writes the files of a Docker volume into a dated archive, and deletes archives that are too old.
#
#   sudo backup.sh VOLUME FOLDER [DAYS]
#   sudo backup.sh my-app_data /var/backups/my-app 14
#
# A database that writes at this moment cannot be copied as files. Let it write a dump first.
set -euo pipefail

[ "$#" -eq 2 ] || [ "$#" -eq 3 ] || { echo "ERROR: This needs a volume, see docker volume ls, and a folder for the archives." >&2; exit 2; }
VOLUME=$1 FOLDER=$2 DAYS=${3:-14}
[[ "$DAYS" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: '$DAYS' is not a number of days." >&2; exit 2; }
# Docker would create a volume that does not exist, and the backup would be empty.
docker volume inspect "$VOLUME" > /dev/null || exit 2

umask 077
mkdir -p "$FOLDER"
FILE=$FOLDER/data-$(date +%F-%H%M%S).tar.gz
trap 'rm -f "$FILE.part"' EXIT
# Under another name first, so that a run that was cut off never looks like a backup
if ! { docker run --rm --network none --read-only --cap-drop ALL --cap-add DAC_OVERRIDE -v "$VOLUME:/data:ro" alpine:3.25 \
    tar -czf - -C /data . > "$FILE.part" && gzip -t "$FILE.part" && mv "$FILE.part" "$FILE"; }; then
    echo "ERROR: The backup of $VOLUME failed. Older ones are still there." >&2
    exit 1
fi
echo "$FILE, $(du -h "$FILE" | cut -f1)"
# Only now, so that there is always one that is complete
find "$FOLDER" -maxdepth 1 \( -name 'data-*.tar.gz' -o -name 'data-*.tar.gz.part' \) -mtime "+$DAYS" -delete
