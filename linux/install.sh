#!/usr/bin/env bash
# Installs or updates a systemd service, or a scheduled job, from a service.conf file.
#
#   sudo ./install.sh [--config FILE]            install or update, then check that it runs
#   sudo ./install.sh [--config FILE] --check    run every check and install nothing (missing images are downloaded)
#        ./install.sh [--config FILE] --print    show the systemd units and change nothing
#
# FILE is ./service.conf if it is not given. Everything that can fail is checked while the old version still runs. When
# the new version does not come up, the old one is put back.
#
# Exit codes: 0 = done, 1 = the new version did not come up, 2 = a check failed and nothing was changed.
set -euo pipefail

TOOLKIT_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$TOOLKIT_DIR/lib/common.sh"
# shellcheck source=linux/lib/config.sh
. "$TOOLKIT_DIR/lib/config.sh"
# shellcheck source=linux/lib/checks.sh
. "$TOOLKIT_DIR/lib/checks.sh"
# shellcheck source=linux/lib/units.sh
. "$TOOLKIT_DIR/lib/units.sh"

# ---------------------------------------------------------------------------------------------------------------------
# Installation
# ---------------------------------------------------------------------------------------------------------------------

prepare_account() {
    local path
    if ! id "$ACCOUNT" > /dev/null 2>&1; then
        echo "Creating the system account $ACCOUNT"
        useradd --system --user-group --no-create-home --home-dir "/var/lib/$NAME" \
            --comment "$ACCOUNT_COMMENT" --shell "$(type -P nologin || echo /bin/false)" "$ACCOUNT"
    fi
    for path in "${WRITABLE_PATHS[@]}"; do
        install -d -o "$ACCOUNT" -g "$(id -gn "$ACCOUNT")" -- "$path"
        # -h and the default -P: links inside the folder are never followed
        chown -hR "$ACCOUNT:$(id -gn "$ACCOUNT")" -- "$path"
    done
}

# Afterwards only root and the account of the service can open the folder: other users, and the other applications of this server, cannot
# read the files in it. COMMAND, ARGUMENT and ENV are not hidden: they are in the unit, which everybody can read.
# The folder belongs to root as before, so the program still cannot change itself.
# Only at the first installation. On a server that runs already, something else can count on the folder. audit.sh says how to close it there.
close_folder() {
    local program why
    ! is_installed || return 0
    program=$(program_folder)
    why=$(why_open "$program" "$CONFIG_DIR" "$ACCOUNT" "${CONF[ACCOUNT]:-}")
    if [ -n "$why" ]; then
        # Somebody can have closed it by hand already.
        [ "$(open_for_all "$program")" != no ] || return 0
        echo "NOTE: every user of this server can still read $program"
        echo "  ${why//$'\n'/$'\n'  }"
    elif chgrp "$(id -gn "$ACCOUNT")" "$CONFIG_DIR" && chmod u=rwx,g=rx,o= "$CONFIG_DIR"; then
        echo "Closing $CONFIG_DIR: only root and the account $ACCOUNT can open it now"
    else
        echo "NOTE: $CONFIG_DIR could not be closed, so other users of this server can still read it."
        echo "  A disk that is read-only does not allow it, and some network drives do not either."
    fi
}

# Writes stdin to a unit file. The rename makes sure that systemd never reads half a file.
write_unit() {
    cat > "$1.new"
    chmod 644 "$1.new"
    mv -f "$1.new" "$1"
}

# Only for root: a Compose file can hold passwords.
write_compose_file() {
    [ ! -f "$1" ] || install -D -m 600 "$1" "$COMPOSE_DIR/$NAME.yaml"
}

stop_units() {
    systemctl stop "$NAME.timer" 2> /dev/null || true
    systemctl stop "$NAME.service" 2> /dev/null || true
}

remove_units() {
    systemctl disable "$NAME.timer" "$NAME.service" > /dev/null 2>&1 || true
    rm -f "$UNIT_DIR/$NAME.service" "$UNIT_DIR/$NAME.timer" "$COMPOSE_DIR/$NAME.yaml"
    systemctl daemon-reload
    systemctl reset-failed "$NAME.service" "$NAME.timer" 2> /dev/null || true
}

start_units() {
    systemctl daemon-reload
    # A crash loop of the old version must not count against the new one.
    systemctl reset-failed "$NAME.service" 2> /dev/null || true
    if [ -f "$UNIT_DIR/$NAME.timer" ]; then
        systemctl enable --quiet "$NAME.timer"
        systemctl start "$NAME.timer"
    else
        systemctl enable --quiet "$NAME.service"
        STARTED=$(date +%s)
        systemctl start "$NAME.service"
    fi
}

service_property() { unit_property "$NAME.service" "$1"; }

# When a project is stopped while it starts, the Docker engine still completes a container that nobody waits for any more, and
# lists it only then. Its name is taken, so the next start fails. systemd starts again, and Compose then takes it over. On a
# busy server this can take several rounds, so HEALTH_TIMEOUT is the limit. A name that somebody else has gets three. A single
# restart for another reason is a failure of the new version.
is_leftover_container() {
    local log names name project
    [ "$TYPE" == compose ] || return 1
    journalctl --sync
    log=$(journalctl -u "$NAME.service" --since "@$STARTED" --no-pager -o cat)
    awk '/is already in use by container/ { taken = 1 }
        /Scheduled restart job/ { if (!taken) other = 1; taken = 0; rounds++ }
        END { exit other || !rounds }' <<< "$log" || return 1
    names=$(sed -nE 's/.*The container name "\/([^"]+)" is already in use by container.*/\1/p' <<< "$log" | sort -u)
    [ "$(service_property NRestarts)" -gt 3 ] || return 0
    for name in $names; do
        project=$(docker container inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$name" 2> /dev/null) || continue
        [ "$project" == "$NAME" ] || return 1
    done
}

# Compose is "active" as soon as it begins to create containers, which can take longer than the five seconds below.
has_running_container() { [ -n "$(docker ps -q --filter "label=com.docker.compose.project=$NAME")" ]; }

# Waits until the service works, and fails when it stops, restarts or never answers.
wait_until_ready() {
    local end=$((SECONDS + CONF[HEALTH_TIMEOUT])) stable=0 health=""
    REASON="it did not become ready within ${CONF[HEALTH_TIMEOUT]} seconds"
    while [ "$SECONDS" -le "$end" ]; do
        case "$(service_property ActiveState)" in
            active) ;;
            failed)
                REASON="it stopped with exit code $(service_property ExecMainStatus)"
                return 1 ;;
        esac
        if [ "$(service_property NRestarts)" -gt 0 ] && ! is_leftover_container; then
            REASON="it stopped right after the start with exit code $(service_property ExecMainStatus)"
            return 1
        fi
        [ "$TYPE" != docker ] ||
            health=$(docker container inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$NAME" 2> /dev/null || echo missing)
        if [ "$health" == unhealthy ]; then
            REASON="the health check of the image reports unhealthy"
            return 1
        elif [ "$(service_property ActiveState)" != active ] || { [ -n "$health" ] && [ "$health" != healthy ]; }; then
            stable=0
        elif [ -n "${CONF[HEALTH_URL]:-}" ]; then
            ! answers "${CONF[HEALTH_URL]}" || return 0
            REASON="${CONF[HEALTH_URL]} did not answer within ${CONF[HEALTH_TIMEOUT]} seconds"
        elif [ "$TYPE" == compose ] && ! has_running_container; then
            stable=0
        else
            stable=$((stable + 1))
            # Without a health check, five seconds without a crash have to be enough.
            [ "$stable" -lt 5 ] || return 0
        fi
        sleep 1
    done
    # A project that builds its images or fills a large volume can need longer for its first container. That is no failure.
    if [ "$TYPE" == compose ] && [ -z "${CONF[HEALTH_URL]:-}" ] && [ "$(service_property ActiveState)" == active ] &&
        [ "$(service_property NRestarts)" -eq 0 ]; then
        echo "NOTE: The project is still starting after ${CONF[HEALTH_TIMEOUT]} seconds, so nobody knows whether it works. Look at: docker compose -p $NAME ps"
        echo "      With HEALTH_URL, and a HEALTH_TIMEOUT that is long enough, the installer waits until it answers."
        return 0
    fi
    return 1
}

# Runs at every end of the script, also after an error, Ctrl+C or a lost connection. Between the first change and the
# moment the new version works, that means: put the old one back.
# shellcheck disable=SC2329 # the trap below calls it
on_exit() {
    local status=$?
    trap '' INT TERM HUP PIPE
    set +e
    if [ "$CHANGING" == yes ]; then
        status=1
        restore_previous
    fi
    [ -z "$BACKUP" ] || rm -rf "$BACKUP"
    exit "$status"
}

restore_previous() {
    echo "ERROR: $NAME did not come up: $REASON. Its last log lines:" >&2
    journalctl -u "$NAME.service" -n 20 --no-pager -o cat >&2
    stop_units
    remove_units
    if [ ! -f "$BACKUP/$NAME.service" ]; then
        record "$NAME" "failed, removed again" "$RUNS"
        echo "The service was removed again. Its log stays available: journalctl -u $NAME" >&2
        return
    fi
    echo "Putting the previous version back" >&2
    if ! write_unit "$UNIT_DIR/$NAME.service" < "$BACKUP/$NAME.service" ||
        { [ -f "$BACKUP/$NAME.timer" ] && ! write_unit "$UNIT_DIR/$NAME.timer" < "$BACKUP/$NAME.timer"; } ||
        ! write_compose_file "$BACKUP/$NAME.yaml"; then
        echo "It could not be written. Copy $BACKUP/$NAME.yaml to $COMPOSE_DIR, the rest to $UNIT_DIR, then run: sudo systemctl daemon-reload" >&2
        record "$NAME" "failed, and the previous version did not come back completely" "$RUNS"
        BACKUP="" # keep the files
        return
    fi
    if [ "$WAS_ACTIVE" == no ]; then
        systemctl daemon-reload
        record "$NAME" "failed, the previous version is back" "$RUNS"
        echo "It was not running before, so it was not started." >&2
    elif start_units; then
        record "$NAME" "failed, the previous version is back" "$RUNS"
    else
        record "$NAME" "failed, and the previous version did not start" "$RUNS"
        echo "The previous version did not start either. See: journalctl -u $NAME" >&2
    fi
}

install_units() {
    CHANGING=no WAS_ACTIVE=no BACKUP=""
    REASON="a step of the installation failed"
    trap on_exit EXIT
    trap 'REASON="the installation was interrupted"; exit 1' INT TERM HUP
    BACKUP=$(mktemp -d)
    render_service > "$BACKUP/new"
    [ -z "$TIMER_LINES" ] || render_timer > "$BACKUP/new-timer"
    [ "$TYPE" != compose ] || cp "$COMPOSE_FILE" "$BACKUP/new-compose"
    if is_installed; then
        cp -p "$UNIT_DIR/$NAME.service" "$BACKUP/"
        [ ! -f "$COMPOSE_DIR/$NAME.yaml" ] || cp -p "$COMPOSE_DIR/$NAME.yaml" "$BACKUP/"
        [ ! -f "$UNIT_DIR/$NAME.timer" ] || cp -p "$UNIT_DIR/$NAME.timer" "$BACKUP/"
        ! systemctl is-active --quiet "$NAME.service" "$NAME.timer" || WAS_ACTIVE=yes
    fi
    if [ "$TYPE" == program ]; then
        prepare_account
        close_folder
    fi

    CHANGING=yes
    if [ -f "$BACKUP/$NAME.service" ]; then
        echo "Stopping the installed version of $NAME"
        stop_units
        remove_units
    fi
    echo "Writing $UNIT_DIR/$NAME.service"
    write_compose_file "$BACKUP/new-compose"
    write_unit "$UNIT_DIR/$NAME.service" < "$BACKUP/new"
    [ -z "$TIMER_LINES" ] || write_unit "$UNIT_DIR/$NAME.timer" < "$BACKUP/new-timer"
    if ! start_units; then
        REASON="systemd could not start it"
        exit 1
    fi
    [ -n "$TIMER_LINES" ] || wait_until_ready || exit 1
    # The new version works. From here on, nothing turns this into a failure, not even a lost connection.
    trap '' INT TERM HUP PIPE
    CHANGING=no
    record "$NAME" installed "$RUNS"
}

print_result() {
    echo
    if [ -n "$TIMER_LINES" ]; then
        echo "The job $NAME is installed. Next run: $(systemctl list-timers "$NAME.timer" --no-legend | awk '{ print $1, $2, $3, $4 }')"
        echo "  Run it now:  sudo systemctl start $NAME"
        echo "  Schedule:    systemctl list-timers $NAME.timer"
    else
        echo "$NAME is running and starts with the system."
        echo "  Status:      systemctl status $NAME"
        echo "  Restart:     sudo systemctl restart $NAME"
    fi
    echo "  Log:         journalctl -u $NAME -f"
    [ -n "$TIMER_LINES" ] || echo "  What is missing for production: sudo $TOOLKIT_COMMAND audit $NAME"
}

main() {
    local config=./service.conf mode=install
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --config)
                [ "$#" -ge 2 ] || fail "--config needs a file name."
                config="$2"
                shift ;;
            --check) mode=check ;;
            --print) mode=print ;;
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            *) fail "Unknown option $1." "See: $0 --help" ;;
        esac
        shift
    done

    load_config "$config"
    if [ "$mode" == print ]; then
        DOCKER_BIN=$(type -P docker || echo /usr/bin/docker)
        echo "### $UNIT_DIR/$NAME.service"
        render_service
        [ -z "$TIMER_LINES" ] || { echo; echo "### $UNIT_DIR/$NAME.timer"; render_timer; }
        exit 0
    fi

    need_root
    [ "$mode" == check ] || lock_service "$NAME"
    [ "$TYPE" == program ] || find_docker
    run_checks
    echo "All checks passed for $NAME ($TYPE)."
    [ "$mode" == install ] || exit 0
    install_units
    print_result || true
}

main "$@"
