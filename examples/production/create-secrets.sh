#!/usr/bin/env bash
# Creates random passwords in ./secrets, once. Files that exist stay as they are: a new password for a database that
# already runs would lock the application out.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

# Only the owner of the folder gets in. The files in it are readable for everybody, because the application in the
# container is another user: Docker mounts each file on its own, and there the folder does not matter.
mkdir -p secrets
chmod 700 secrets
umask 022

# The address of the database contains the password, so one without the other would not fit.
if [ -e secrets/database_url ] && [ ! -e secrets/database_password ]; then
    echo "ERROR: secrets/database_password is missing. It is in secrets/database_url, between 'app:' and '@'. Write it back." >&2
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
