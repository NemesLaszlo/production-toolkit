#!/usr/bin/env bash
# Shows what an installed service, and this server, still need for production. Changes nothing.
#
#   sudo ./audit.sh [--config FILE]
#
#   ok    is fine
#   FIX   should be repaired. The line below says how
#   LOOK  a script cannot know this. Somebody has to look
#
# Exit codes: 0 = nothing to fix, 1 = something to fix, 2 = it could not check.
set -Eeuo pipefail
# Something unexpected is no result: without this, a check that breaks would look like "something to fix".
trap 'echo "ERROR: the audit broke off in line $LINENO of ${BASH_SOURCE[0]}. What is above is not complete." >&2; exit 2' ERR

TOOLKIT_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$TOOLKIT_DIR/lib/common.sh"
# shellcheck source=linux/lib/config.sh
. "$TOOLKIT_DIR/lib/config.sh"
# shellcheck source=linux/lib/checks.sh
. "$TOOLKIT_DIR/lib/checks.sh"
# shellcheck source=linux/lib/units.sh
. "$TOOLKIT_DIR/lib/units.sh"
# shellcheck source=linux/lib/audit.sh
. "$TOOLKIT_DIR/lib/audit.sh"

show_log() { echo "sudo $TOOLKIT_COMMAND logs $1"; }
# shellcheck disable=SC2034 # lib/audit.sh reads them
SET_PORT="with PORT=" SET_ENV="ENV="

# ---------------------------------------------------------------------------------------------------------------------
# The service
# ---------------------------------------------------------------------------------------------------------------------

audit_state() {
    if [ "$(render_service)" == "$(cat "$UNIT_DIR/$NAME.service")" ] &&
        { [ -z "$TIMER_LINES" ] || [ "$(render_timer)" == "$(cat "$UNIT_DIR/$NAME.timer" 2> /dev/null)" ]; } &&
        { [ "$TYPE" != compose ] || cmp -s "$COMPOSE_FILE" "$COMPOSE_DIR/$NAME.yaml"; }; then
        ok "What is installed is what service.conf says"
    else
        fix "service.conf, or the toolkit, has changed since the installation" "Run: sudo $TOOLKIT_COMMAND install $NAME"
    fi
    if [ -n "$TIMER_LINES" ]; then
        audit_job "$NAME" "The job"
        return
    fi
    audit_running
    [ "$RUNNING" == yes ] || return 0
    if [ -z "${CONF[HEALTH_URL]:-}" ]; then
        fix "HEALTH_URL is not set, so an update that does not work is not noticed" \
            "Add an address that answers when the application works: HEALTH_URL=http://127.0.0.1:8080/health"
    elif answers "${CONF[HEALTH_URL]}"; then
        ok "${CONF[HEALTH_URL]} answers"
    else
        fix "${CONF[HEALTH_URL]} does not answer" "Run: sudo $TOOLKIT_COMMAND logs $NAME"
    fi
}

audit_version() {
    local images=()
    case "$TYPE" in
        program)
            if [[ "$RUNS" == *releases/* ]]; then
                ok "Each version has a folder of its own, so going back is possible"
            else
                fix "There is no folder for each version, so there is no way back after an update" \
                    "Put the program into releases/1.0.0, and name that folder in service.conf: WORKING_FOLDER=./releases/1.0.0" \
                    "and COMMAND=./releases/1.0.0/..., when the program itself is in it"
            fi
            return ;;
        docker) images=("${CONF[IMAGE]}") ;;
        compose) mapfile -t images < <(compose_images "$COMPOSE_FILE") ;;
    esac
    audit_images "${images[@]}"
}

audit_secrets() {
    local entry names=() secrets="$ENV_FILE"
    for entry in "${LIST_ENV[@]}"; do
        ! is_open_secret "$entry" || names+=("${entry%%=*}")
    done
    if [ "${#names[@]}" -gt 0 ]; then
        fix "These look like secrets, and every user of the server can read them in the unit: ${names[*]}" \
            "Move the lines from ENV in service.conf to a file that ENV_FILE names, and then run: sudo $TOOLKIT_COMMAND install $NAME"
    else
        ok "No secret in ENV of service.conf"
    fi
    [ -n "$secrets" ] || [ "$TYPE" != compose ] || [ ! -f "$(dirname "$COMPOSE_FILE")/.env" ] || secrets="$(dirname "$COMPOSE_FILE")/.env"
    if [ -n "$secrets" ]; then
        audit_secret_file "$secrets"
    fi
}

audit_program() {
    local score program
    if [ "$ACCOUNT" == root ]; then
        fix "It runs as root" "Remove ACCOUNT from service.conf: the installer then creates an account of its own"
    else
        ok "It runs as the account $ACCOUNT"
    fi
    audit_readers "$(program_folder)" "$CONFIG_DIR" "$ACCOUNT" "${CONF[ACCOUNT]:-}"
    program=$(realpath "$PROGRAM")
    [[ "$PROGRAM" == "$CONFIG_DIR"/* || "$program" == "$(program_folder)"/* || "$program" == /usr/* ]] || [ "$(open_for_all "$(dirname "$program")")" == no ] ||
        look "Every user of this server can read $PROGRAM, which is not in $CONFIG_DIR" \
            "Fine for a runtime such as Java or Node.js. When it is your own program, move it into this folder"
    if [ "${CONF[HARDENING]}" == no ]; then
        fix "The sandbox is off" "Remove HARDENING=no from service.conf. When something fails then: docs/hardening.md"
    else
        score=$(systemd-analyze security "$NAME.service" --no-pager 2> /dev/null | sed -n 's/.*exposure level for .*: \([0-9.]*\) .*/\1/p' || true)
        ok "The sandbox is on${score:+. systemd rates its rights with $score, from 0 for none to 10 for all}"
    fi
}

audit_backup() {
    case "$NAME" in *-backup | *-offsite) return 0 ;; esac
    if is_job "$NAME-backup"; then
        audit_job "$NAME-backup" "The backup job $NAME-backup"
    elif [ -z "$TIMER_LINES" ]; then
        look "There is no job named $NAME-backup" "If $NAME keeps data, and nothing else copies it: docs/operations.md#backups"
    fi
}

main() {
    local config=./service.conf entry folders
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --config)
                [ "$#" -ge 2 ] || fail "--config needs a file name."
                config="$2"
                shift ;;
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            *) fail "Unknown option $1." "See: $0 --help" ;;
        esac
        shift
    done
    need_root
    load_config "$config"
    folders=("$CONFIG_DIR")
    is_installed || fail "$NAME is not installed." "Run: sudo $TOOLKIT_COMMAND install $NAME"
    if [ "$TYPE" != program ]; then
        find_docker
        docker version > /dev/null 2>&1 || fail "The Docker engine does not answer." "Start it with: sudo systemctl enable --now docker"
    fi

    echo "$NAME"
    audit_state
    audit_version
    audit_secrets
    if [ "$TYPE" == program ]; then audit_program; audit_listening; else audit_containers; fi
    audit_backup
    echo
    echo "This server"
    if [ "$TYPE" == program ]; then
        folders+=("$WORKING_FOLDER" "/var/lib/$NAME" "${WRITABLE_PATHS[@]}")
    else
        # The volumes with a name are in the folder of Docker.
        folders+=("$(docker info -f '{{.DockerRootDir}}')")
        for entry in "${VOLUMES[@]}"; do [[ "$entry" != /* ]] || folders+=("${entry%%:*}"); done
    fi
    audit_server "${folders[@]}"
    if [ -z "$TIMER_LINES" ]; then
        echo
        audit_person
    fi
    audit_end "write the reason into service.conf"
}

main "$@"
