#!/usr/bin/env bash
# Starts another version of an image in a Compose file, and goes back when it does not get healthy.
#
#   sudo update.sh FOLDER IMAGE:VERSION [SECONDS]
#   sudo update.sh /opt/my-app ghcr.io/me/my-app:1.1.0
#
# It changes only the lines "image:" of this image in FOLDER/compose.yaml. SECONDS: how long it may take, 60 without it.
# Exit code: 0 the version runs, 1 it did not and the old one is back, 2 nothing was changed.
set -euo pipefail

fail() {
    echo "ERROR: $1" >&2
    shift
    [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
    exit 2
}

[ "$#" -eq 2 ] || [ "$#" -eq 3 ] || fail "This needs a folder and an image." "sudo $0 /opt/my-app ghcr.io/me/my-app:1.1.0"
FILE=${1%/}/compose.yaml IMAGE=$2 SECONDS_TO_WAIT=${3:-60}
[[ "$IMAGE" =~ ^[a-z0-9][a-zA-Z0-9./:_-]*:[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || fail "'$IMAGE' is not an image with a version."
[ "${IMAGE##*:}" != latest ] || fail "'latest' is not a version: there would be no way back."
[[ "$SECONDS_TO_WAIT" =~ ^[1-9][0-9]{0,3}$ ]] || fail "'$SECONDS_TO_WAIT' is not a number of seconds."
[ "$(id -u)" -eq 0 ] || fail "This needs root. Run it with sudo."
[ -f "$FILE" ] || fail "There is no $FILE."
REAL_FILE=$(readlink -f "$FILE") # it can be a link
for tool in flock setsid; do command -v "$tool" > /dev/null || fail "This needs $tool, from the package util-linux."; done

# The name of the image without its version, with the characters that mean something in a pattern taken literally
repository=${IMAGE%:*}
pattern="^([[:space:]]*(- )?image:[[:space:]]*[\"']?)${repository//./\\.}(:[^[:space:]\"'#]*)?"
grep -qE "$pattern([\"'[:space:]]|$)" "$FILE" || fail "$FILE has no line with this image: $repository"

# Only one update at a time. Nobody but root can open this file.
umask 077
exec 9> "/run/by-hand-compose-update.lock"
flock -n 9 || fail "Another update is running."
WORK=$(mktemp -d) || fail "No temporary folder could be created. Is the disk full?"
trap 'rm -rf "$WORK" "$REAL_FILE.update"' EXIT
umask 022

COMPOSE=(docker compose --project-directory "$(dirname "$FILE")" -f "$FILE")
START=("${COMPOSE[@]}" up --detach --wait --wait-timeout "$SECONDS_TO_WAIT")
# In one step, so that a full disk never leaves half a file
write_file() { cp -p "$1" "$REAL_FILE.update" && mv -f "$REAL_FILE.update" "$REAL_FILE"; }

{ cp -p "$FILE" "$WORK/old.yaml" && cp -p "$FILE" "$WORK/new.yaml"; } || fail "The copies in $WORK could not be written. Is the disk full?"
sed -i -E "s~$pattern([\"'[:space:]]|\$)~\\1$IMAGE\\4~" "$WORK/new.yaml" || fail "The copies in $WORK could not be written. Is the disk full?"
docker compose --project-directory "$(dirname "$FILE")" -f "$WORK/new.yaml" config --quiet || fail "Docker does not accept the file with the new version."
# While the old version still runs
docker image inspect "$IMAGE" > /dev/null 2>&1 || docker pull "$IMAGE" || fail "$IMAGE could not be downloaded." \
    "Does the version exist? Is root signed in to the registry: sudo docker login"

go_back() {
    # Nothing may stop this any more, also not a message that nobody can read because the connection is lost.
    trap '' HUP INT TERM PIPE
    set +e
    echo "$IMAGE does not work. The last lines of the log:" >&2
    "${COMPOSE[@]}" logs --tail 20 >&2
    echo "Starting the version from before. This can take $SECONDS_TO_WAIT seconds, and Ctrl+C does not stop it." >&2
    if ! write_file "$WORK/old.yaml"; then
        trap - EXIT
        echo "ERROR: $FILE could not be written. It still has the new version. The file from before is $WORK/old.yaml" >&2
    # Docker ends when it cannot write its messages, so they go into a file. It also listens for Ctrl+C itself, although this script
    # ignores it: in a session of its own, the key does not reach it.
    elif setsid --wait "${START[@]}" > "$WORK/log" 2>&1; then
        echo "The version from before runs again." >&2
    else
        tail -n 20 "$WORK/log" >&2
        echo "The version from before was started again, but does not get healthy either. Look at: sudo docker compose -f $FILE logs" >&2
    fi
    exit 1
}

trap go_back HUP INT TERM PIPE
write_file "$WORK/new.yaml" || fail "$FILE could not be written. The old version still runs."
"${START[@]}" || go_back
# From here on it is done, also when nobody can read the messages.
trap '' HUP INT TERM PIPE
set +e
echo "$IMAGE runs."
health=$("${COMPOSE[@]}" ps -q | xargs -r docker inspect -f '{{if .State.Health}}yes{{end}}')
if [[ "$health" != *yes* ]]; then
    echo "NOTE: No container has a health check. Docker was content as soon as it was started: look yourself whether it answers."
fi
exit 0
