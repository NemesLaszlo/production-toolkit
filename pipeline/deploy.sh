#!/usr/bin/env bash
# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/linux.md, "Update from a pipeline"
#
# Copy this file next to service.conf, change the two lines below, and let it belong to root with mode 755.
# Usage:  sudo /opt/my-app/deploy.sh 1.4.0
set -euo pipefail

# What stands in front of the version, in service.conf or compose.yaml. For a program: releases/
BEFORE=ghcr.io/me/my-app:
TOOLKIT=/opt/service-deployment-toolkit

cd "$(dirname "${BASH_SOURCE[0]}")"
version=${1:-}
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: '$version' is not a version such as 1.4.0" >&2
    exit 2
fi
# Two at the same time would get in each other's way.
exec 9< service.conf
flock --nonblock 9 || { echo "ERROR: another deployment runs at the moment" >&2; exit 2; }

files=(service.conf)
[ ! -f compose.yaml ] || files+=(compose.yaml)
# shellcheck disable=SC2001 # the built-in replacement cannot put a backslash in front of what it found
pattern="($(sed 's/[][\.*^$+?(){}]/\\&/g' <<< "$BEFORE"))[0-9]+\.[0-9]+\.[0-9]+"
places=$(grep -hF -- "$BEFORE" "${files[@]}" | grep -v '^[[:space:]]*#' || true)
if [ -z "$places" ]; then
    echo "ERROR: '$BEFORE' is not in ${files[*]}. Correct BEFORE in $0" >&2
    exit 2
fi
# Every place needs a plain version. In v1.4.0, 1.4 or 1.4.0@sha256:... nothing or only a part would be replaced, and the old
# version would be installed again without an error.
rest=$(sed -E "s|$pattern([^[:alnum:]_.+@-]\|$)|\2|g" <<< "$places")
if [[ "$rest" == *"$BEFORE"* ]]; then
    echo "ERROR: behind '$BEFORE' there has to be a version such as 1.4.0 and nothing else, in every place of ${files[*]}" >&2
    exit 2
fi

# The files name the version that runs, whatever happens: after a rollback, that is the previous one again.
code=1
restore() {
    [ "$code" -eq 0 ] || for file in "${files[@]}"; do cat "$file.previous" > "$file"; done
    exit "$code"
}
for file in "${files[@]}"; do cp -p "$file" "$file.previous"; done
trap restore EXIT
# After Ctrl+C or a lost connection, the installer puts the old version back. Wait for it, and then restore the files.
trap : INT TERM HUP PIPE
for file in "${files[@]}"; do
    # Writes into the same file and does not replace it, so that the lock above stays with it.
    sed -E "s|$pattern|\1$version|g" "$file.previous" > "$file"
done
code=0
"$TOOLKIT/linux/install.sh" --config service.conf || code=$?
