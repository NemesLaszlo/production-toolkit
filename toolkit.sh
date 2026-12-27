#!/usr/bin/env bash
# Runs applications as services on this server. NAME is the name of your application, such as my-app.
#
# The first time:
#   sudo ./toolkit.sh new NAME               create /opt/NAME/service.conf, which says what runs and how
#   sudo ./toolkit.sh check NAME             look for problems and change nothing
#   sudo ./toolkit.sh install NAME           start it, now and after every restart of the server
#   sudo ./toolkit.sh audit NAME             show what is still missing for production
#
# Later:
#   sudo ./toolkit.sh update NAME VERSION    run another version. When it does not work, the old one comes back
#   sudo ./toolkit.sh install NAME           apply a change of service.conf
#   sudo ./toolkit.sh status [NAME]          one service, or all of them
#   sudo ./toolkit.sh logs NAME [-f]         the last lines of its log; -f follows it
#   sudo ./toolkit.sh history [NAME]         who installed which version, and when
#   sudo ./toolkit.sh start|stop|restart NAME
#   sudo ./toolkit.sh show NAME              the systemd units that "install" would write
#   sudo ./toolkit.sh uninstall NAME         remove the service and keep its data
#
# In the place of NAME, the path of a service.conf or its folder works too. More options: ./toolkit.sh COMMAND --help
# The guide: docs/first-app.md
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$ROOT/linux/lib/common.sh"
# shellcheck source=linux/lib/config.sh
. "$ROOT/linux/lib/config.sh"

usage() { sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"; }

services() {
    local unit
    for unit in "$UNIT_DIR"/*.service; do
        ! grep -qsF "$MARKER" "$unit" || basename "$unit" .service
    done
}

# Sets NAME, a service that is installed, from a name or a path.
installed_name() {
    local config
    case "$1" in
        */* | *.conf)
            config=$(find_config "$1")
            read_config "$config"
            NAME="${CONF[NAME]:-}" ;;
        *) NAME="$1" ;;
    esac
    require_name "$NAME"
    is_ours "$NAME" || fail "$NAME is not installed." "Installed: $(services | paste -sd' ')" "Install it with: sudo $TOOLKIT_COMMAND install $NAME"
}

# One word for the state of a service, or of a job, which rests between its runs.
state() {
    local active
    active=$(unit_property "$1.service" ActiveState)
    if ! is_job "$1"; then
        case "$active" in active) echo running ;; inactive) echo stopped ;; *) echo "$active" ;; esac
    elif [ "$active" == activating ]; then
        echo working
    elif [ "$(unit_property "$1.service" Result)" != success ]; then
        echo failed
    elif systemctl is-active --quiet "$1.timer"; then
        echo waiting
    else
        echo stopped
    fi
}

next_run() { systemctl list-timers "$1.timer" --no-legend | awk '{ print $1, $2, $3, $4 }'; }

list() {
    local name note
    [ -n "$(services)" ] || { echo "Nothing is installed yet. Start with: sudo $TOOLKIT_COMMAND new my-app"; return; }
    printf '%-24s %-10s %s\n' NAME STATE RUNS
    for name in $(services); do
        note=$(unit_note "$name" Runs)
        ! is_job "$name" || note+="  (next run: $(next_run "$name"))"
        printf '%-24s %-10s %s\n' "$name" "$(state "$name")" "$note"
    done
}

# Ends with 1 when the service does not work, and with 2 when its health address could not be asked, so that a script can ask too.
status() {
    local now url="" config memory works=0
    now=$(state "$NAME")
    config=$(unit_note "$NAME" Source)
    echo "$NAME is $now"
    echo "  Runs:         $(unit_note "$NAME" Runs)"
    if is_job "$NAME"; then
        echo "  Last run:     $(unit_property "$NAME.service" ExecMainStartTimestamp), exit code $(unit_property "$NAME.service" ExecMainStatus)"
        echo "  Next run:     $(next_run "$NAME")"
    else
        echo "  Since:        $(unit_property "$NAME.service" ActiveEnterTimestamp), $(unit_property "$NAME.service" NRestarts) restarts after a crash"
        memory=$(unit_property "$NAME.service" MemoryCurrent)
        # Not for a container, whose memory belongs to Docker. A service that is stopped has "[not set]".
        if [[ "$memory" =~ ^[0-9]+$ ]] && grep -q '^User=' "$UNIT_DIR/$NAME.service"; then
            echo "  Memory:       $((memory / 1048576)) MB"
        fi
        echo "  With system:  $(systemctl is-enabled "$NAME.service" 2> /dev/null || true)"
        # In a shell of its own: a mistake in the file, which somebody edits right now, says nothing about the service.
        url=$( (read_config "$config" && echo "${CONF[HEALTH_URL]:-}") 2> /dev/null) || url=""
        if [ -n "$url" ]; then
            if answers "$url"; then url+=" answers"; else url+=" does not answer" now="not healthy"; fi
            echo "  Health:       $url"
        elif [ ! -r "$config" ] && [ "$(id -u)" -ne 0 ]; then
            echo "  Health:       only root can read the settings. Run it with sudo"
            works=2
        fi
    fi
    echo "  Settings:     $config"
    echo "  Log:          sudo $TOOLKIT_COMMAND logs $NAME"
    case "$now" in running | waiting | working) return "$works" ;; *) return 1 ;; esac
}

history() {
    local lines
    need_root # Others do not see the whole journal, and an empty list would be a wrong answer.
    # Everybody can write into the journal under this name, but only root installs services.
    lines=$(journalctl -t production-toolkit _UID=0 --no-pager -q -o short-iso | sed -E 's/^([^ ]+) [^ ]+ production-toolkit(\[[0-9]+\])?: /\1  /')
    [ -z "$1" ] || lines=$(awk -v name="$1" '$2 == name' <<< "$lines")
    if [ -n "$lines" ]; then echo "$lines"; else echo "The journal has no installation${1:+ of $1}. It keeps entries only for a limited time."; fi
}

main() {
    local command="${1:-help}" name="${2:-}" config
    [ "$#" -eq 0 ] || shift
    case "$command" in
        help | -h | --help) usage; return ;;
        list) list; return ;;
        new) exec "$ROOT/linux/new.sh" "$@" ;;
        status) [ -n "$name" ] || { list; return; } ;;
        history)
            [ -z "$name" ] || require_name "$name"
            history "$name"
            return ;;
        check | install | show | update | audit | logs | start | stop | restart | uninstall) ;;
        *) fail "Unknown command '$command'." "See: $0 help" ;;
    esac
    [ -n "$name" ] || fail "Which one? For example: sudo $0 $command my-app" "Installed: $(services | paste -sd' ')"
    shift
    if [ "$name" == --help ] || [ "$name" == -h ]; then
        if [[ "$command" =~ ^(install|update|audit|uninstall)$ ]]; then exec "$ROOT/linux/$command.sh" --help; fi
        usage
        return
    fi

    case "$command" in
        check | install | show | update | audit)
            config=$(find_config "$name")
            case "$command" in
                check) exec "$ROOT/linux/install.sh" --config "$config" --check "$@" ;;
                install) exec "$ROOT/linux/install.sh" --config "$config" "$@" ;;
                show) exec "$ROOT/linux/install.sh" --config "$config" --print "$@" ;;
                audit) exec "$ROOT/linux/audit.sh" --config "$config" "$@" ;;
                update)
                    [[ "${1:-}" != "" && "$1" != -* ]] || fail "Which version? For example: sudo $0 update $name 1.4.0"
                    exec "$ROOT/linux/update.sh" --config "$config" --version "$@" ;;
            esac ;;
        uninstall)
            # By its name, also when service.conf is gone.
            case "$name" in
                */* | *.conf) config=$(find_config "$name"); exec "$ROOT/linux/uninstall.sh" --config "$config" ;;
                *) exec "$ROOT/linux/uninstall.sh" --name "$name" ;;
            esac ;;
    esac

    installed_name "$name"
    case "$command" in
        status) status ;;
        logs) exec journalctl -u "$NAME.service" -o short-iso -n 100 "$@" ;;
        *)
            need_root
            systemctl "$command" "$NAME.service"
            echo "$NAME is $(state "$NAME")"
            ! is_job "$NAME" || [ "$command" != stop ] || echo "Its next run: $(next_run "$NAME"). To stop that too: sudo systemctl stop $NAME.timer" ;;
    esac
}

main "$@"
