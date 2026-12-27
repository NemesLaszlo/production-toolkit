#!/usr/bin/env bash
# Removes a service or a scheduled job that install.sh created.
#
#   sudo ./uninstall.sh [--config FILE]    FILE is ./service.conf if it is not given
#   sudo ./uninstall.sh --name NAME        when service.conf is gone
#
# Data is never deleted: volumes, data folders, images and the service account stay, and the script prints the commands
# that remove them.
set -euo pipefail

TOOLKIT_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$TOOLKIT_DIR/lib/common.sh"

# Reads NAME alone. The rest of service.conf may be broken or point to files that are gone.
name_from_config() {
    need_access "$1"
    [ -f "$1" ] || fail "The configuration file $1 does not exist." "Name the service instead: $0 --name NAME"
    sed -e '1s/^\xEF\xBB\xBF//' "$1" | sed -nE 's/^[[:space:]]*(LINUX_)?NAME[[:space:]]*=[[:space:]]*([^[:space:]]*)[[:space:]]*$/\1 \2/p' |
        sort -r | awk 'NR == 1 { print $NF }'
}

main() {
    local config=./service.conf name="" unit account image="" volumes="" runs folder
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --config | --name)
                [ "$#" -ge 2 ] || fail "$1 needs a value."
                if [ "$1" == --config ]; then config="$2"; else name="$2"; fi
                shift ;;
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            *) fail "Unknown option $1." "See: $0 --help" ;;
        esac
        shift
    done
    [ -n "$name" ] || name=$(name_from_config "$config")
    [[ "$name" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || fail "'$name' is not the name of a service of this toolkit."
    need_root

    unit="$UNIT_DIR/$name.service"
    if [ ! -f "$unit" ]; then
        echo "$name is not installed."
        exit 0
    fi
    grep -qF "$MARKER" "$unit" || fail "The service $name was not created by this toolkit, so it is left alone."
    account=$(sed -n 's/^User=//p' "$unit")
    if [ -z "$account" ] && type -P docker > /dev/null; then
        # Only a running container still knows them. After the stop it is gone.
        image=$(docker container inspect -f '{{.Config.Image}}' "$name" 2> /dev/null || true)
        volumes=$(docker container inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}' "$name" 2> /dev/null || true)
        volumes+=$(docker volume ls -q --filter "label=com.docker.compose.project=$name" 2> /dev/null | tr '\n' ' ' || true)
    fi

    runs=$(unit_note "$name" Runs)
    folder=$(dirname "$(unit_note "$name" Source)")
    lock_service "$name"
    echo "Stopping $name"
    ! grep -qsF "$MARKER" "$UNIT_DIR/$name.timer" || systemctl disable --now "$name.timer" > /dev/null 2>&1 || true
    systemctl stop "$name.service" || echo "WARNING: $name did not stop cleanly. See: journalctl -u $name" >&2
    systemctl disable "$name.service" > /dev/null 2>&1 || true
    rm -f "$unit" "$COMPOSE_DIR/$name.yaml"
    ! grep -qsF "$MARKER" "$UNIT_DIR/$name.timer" || rm -f "$UNIT_DIR/$name.timer"
    systemctl daemon-reload
    systemctl reset-failed "$name.service" 2> /dev/null || true

    record "$name" removed "$runs"
    echo "$name was removed. Its data was not deleted. When you are sure, delete what is left with:"
    if [ -n "$account" ]; then
        [ ! -d "/var/lib/$name" ] || echo "  sudo rm -r /var/lib/$name"
        # Not when another service still runs with this account.
        if [ "$(getent passwd "$account" | cut -d: -f5)" == "$ACCOUNT_COMMENT" ] && ! grep -qsx "User=$account" "$UNIT_DIR"/*.service &&
            ! grep -Fqx -- "$account" <<< "$(systemctl show --property=User --value '*.service')"; then
            # The number of a deleted group can go to the next account, which could then open the folder.
            [ "$(stat -c %G "$folder" 2> /dev/null)" != "$(id -gn "$account")" ] || echo "  sudo chgrp root \"$folder\""
            echo "  sudo userdel $account"
        fi
    fi
    [ -z "${volumes// /}" ] || echo "  sudo docker volume rm ${volumes% }"
    [ -z "$image" ] || echo "  sudo docker rmi $image"
}

main "$@"
