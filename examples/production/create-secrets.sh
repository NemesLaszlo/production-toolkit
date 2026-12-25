#!/usr/bin/env bash
# Creates random passwords in ./secrets, once. Files that exist stay as they are: a new password for a database that
# already runs would lock the application out.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

# Only the owner of the folder gets in. The files in it are readable for everybody, because the application in the
# container is another user: Docker mounts each file on its own, and there the folder does not matter.
mkdir -p -m 700 secrets
chmod 700 secrets
umask 022

# Some of the files and not all of them: new ones would not fit to a database that already runs.
missing=()
for file in admin_password database_password database_url; do [ -e "secrets/$file" ] || missing+=("$file"); done
if [ "${#missing[@]}" -gt 0 ] && [ "${#missing[@]}" -lt 3 ]; then
    echo "ERROR: missing in secrets: ${missing[*]}. Bring them back from the backup. If the application has never run, delete the" >&2
    echo "  folder secrets and run this again." >&2
    exit 1
fi

create() { # <file> <content>
    if [ -e "secrets/$1" ]; then
        echo "secrets/$1 exists and is kept"
    else
        printf '%s' "$2" > "secrets/$1"
        echo "secrets/$1 created"
    fi
}
random() { od -An -N 24 -tx1 /dev/urandom | tr -d ' \n'; }

create admin_password "$(random)"
create database_password "$(random)"
create database_url "postgres://app:$(cat secrets/database_password)@db/app?sslmode=disable"
