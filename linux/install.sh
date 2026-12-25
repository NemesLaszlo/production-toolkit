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

TOOLKIT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=linux/lib.sh
. "$TOOLKIT_DIR/lib.sh"

UNIT_DIR=/etc/systemd/system

# ---------------------------------------------------------------------------------------------------------------------
# Checks. They change nothing.
# ---------------------------------------------------------------------------------------------------------------------

# Whoever can change these files decides what the service runs, for Docker with the rights of root.
check_folder_safety() {
    local path parent secrets="$ENV_FILE" unsafe=() foreign=()
    local -A parents=()
    local paths=("$CONFIG_DIR" "$CONFIG_FILE")
    [ -z "$ENV_FILE" ] || paths+=("$ENV_FILE")
    [ "$TYPE" != program ] || paths+=("$PROGRAM")
    [ "$TYPE" != compose ] || paths+=("$COMPOSE_FILE")
    # Compose reads this file by itself when no other one is named.
    if [ "$TYPE" == compose ] && [ -z "$ENV_FILE" ]; then
        secrets="$(dirname "$COMPOSE_FILE")/.env"
        [ -e "$secrets" ] || [ -L "$secrets" ] || secrets=""
    fi
    [ -z "$secrets" ] || [ "$secrets" == "$ENV_FILE" ] || paths+=("$secrets")
    for path in "${paths[@]}"; do
        # -L: a link always looks writable, its target counts
        [ -z "$(find -L "$path" -maxdepth 0 -perm /022)" ] || unsafe+=("$path")
        [ -z "$(find -L "$path" -maxdepth 0 ! -user 0)" ] || foreign+=("$path")
        for parent in "$(dirname "$path")" "$(dirname "$(realpath "$path")")"; do
            while [ "$parent" != / ]; do
                [ "$parent" == "$CONFIG_DIR" ] || parents[$parent]=1
                parent=$(dirname "$parent")
            done
        done
    done
    # Whoever can write to a folder above can rename what is in it and put something else in its place. The sticky bit,
    # which /tmp has, prevents that. The group root has no other members.
    for parent in "${!parents[@]}"; do
        [ -z "$(find -L "$parent" -maxdepth 0 ! -perm -1000 \( -perm -002 -o -perm -020 ! -group 0 \))" ] || unsafe+=("$parent")
        [ -z "$(find -L "$parent" -maxdepth 0 ! -user 0)" ] || foreign+=("$parent")
    done
    if [ "${#unsafe[@]}" -gt 0 ]; then
        fail "Other users can change what this service runs:" "${unsafe[@]}" \
            "Take that right away with: sudo chmod go-w <path>" "A good place for an application is a folder below /opt."
    fi
    if [ "${#foreign[@]}" -gt 0 ]; then
        echo "NOTE: these do not belong to root, so their owner can change what the service runs:"
        printf '  %s\n' "${foreign[@]}"
        echo "  That is fine for an administrator. Otherwise run: sudo chown root:root <path>"
    fi
    if [ -n "$secrets" ] && [ -n "$(find -L "$secrets" -maxdepth 0 \( -perm /004 -o -perm /040 ! -group root \))" ]; then
        echo "NOTE: other users of this host can read $secrets. If it holds secrets, run: sudo chmod 600 \"$secrets\""
    fi
}

# account_can <-r|-x> <path>: tests with the rights of the service account, or of nobody while it does not exist yet.
account_can() {
    local user=65534 group=65534
    if id "$ACCOUNT" > /dev/null 2>&1; then
        user=$(id -u "$ACCOUNT")
        group=$(id -g "$ACCOUNT")
    fi
    if [ "$user" -eq 65534 ]; then
        setpriv --reuid="$user" --regid="$group" --clear-groups test "$1" "$2"
    else
        setpriv --reuid="$user" --regid="$group" --init-groups test "$1" "$2"
    fi
}

# An account that was there before belongs to something else, such as the user backup of Debian.
is_own_account() {
    [ "$(getent passwd "$1" | cut -d: -f5)" == "$ACCOUNT_COMMENT" ] || { is_installed && grep -qx "User=$1" "$UNIT_DIR/$NAME.service"; }
}

check_program() {
    if [ -z "${CONF[ACCOUNT]:-}" ]; then
        ! id "$ACCOUNT" > /dev/null 2>&1 || is_own_account "$ACCOUNT" ||
            fail "An account named $ACCOUNT already exists, and this toolkit did not create it." \
                "Choose another NAME, or write ACCOUNT=$ACCOUNT if the service is meant to run as this account."
    else
        id "$ACCOUNT" > /dev/null 2>&1 || fail "ACCOUNT $ACCOUNT does not exist." \
            "Create it first, or leave ACCOUNT out: the installer then creates the system account $NAME."
    fi
    account_can -x "$CONFIG_DIR" || fail "The account $ACCOUNT cannot open $CONFIG_DIR." \
        "Move the application to a folder that other accounts can open, such as /opt/$NAME, or run: sudo chmod o+x <folder>"
    account_can -x "$PROGRAM" || fail "The account $ACCOUNT cannot run $PROGRAM." "Run: sudo chmod o+rx \"$PROGRAM\""
}

find_docker() {
    DOCKER_BIN=$(PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin type -P docker) ||
        fail "Docker is not installed." "See https://docs.docker.com/engine/install/"
}

check_docker() {
    docker version > /dev/null 2>&1 || fail "The Docker engine does not answer." "Start it with: sudo systemctl enable --now docker"
    if [ "$TYPE" == docker ]; then
        # An existing container with this name that the toolkit did not start belongs to somebody else.
        local owner
        if owner=$(docker container inspect -f "{{index .Config.Labels \"$LABEL\"}}" "$NAME" 2> /dev/null) && [ "$owner" != "$NAME" ]; then
            fail "A container named $NAME already exists, and this toolkit did not create it." \
                "Remove it with: sudo docker rm -f $NAME    (data inside the container is lost, volumes are kept)" \
                "or choose another NAME in $CONFIG_FILE."
        fi
        if ! docker image inspect "${CONF[IMAGE]}" > /dev/null 2>&1; then
            echo "Downloading ${CONF[IMAGE]}"
            docker pull --quiet "${CONF[IMAGE]}" || fail "The image ${CONF[IMAGE]} is not on this host and could not be downloaded."
        fi
        note_root_image
    else
        docker compose version > /dev/null 2>&1 || fail "The Compose plugin of Docker is not installed." \
            "See https://docs.docker.com/compose/install/linux/"
        build_compose_command "$COMPOSE_FILE"
        "${COMPOSE[@]}" config --quiet || fail "Docker Compose does not accept $COMPOSE_FILE."
        if ! is_installed && [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$NAME")" ]; then
            fail "A Compose project named $NAME already exists, and this toolkit did not start it." \
                "Stop it with: sudo docker compose -p $NAME down    (volumes are kept)" "or choose another NAME in $CONFIG_FILE."
        fi
        # Downloads the images while the old version still runs. Services that are built have no image to download.
        "${COMPOSE[@]}" pull --quiet --policy missing --ignore-buildable || fail "The images of $COMPOSE_FILE could not be downloaded."
    fi
}

note_root_image() {
    local entry
    case "$(docker image inspect -f '{{.Config.User}}' "${CONF[IMAGE]}")" in
        "" | 0 | 0:* | root | root:*) ;;
        *) return 0 ;;
    esac
    for entry in "${LIST_DOCKER_OPTION[@]}"; do
        case "$entry" in --user=* | -u* | --cap-drop=ALL | --cap-drop=all) return 0 ;; esac
    done
    echo "NOTE: the image ${CONF[IMAGE]} starts as root. Safer, when the application allows it: an image that does not, or"
    echo "  DOCKER_OPTION=--user=<uid>:<gid>, or at least DOCKER_OPTION=--cap-drop=ALL. See docs/hardening.md"
}

is_installed() { [ -f "$UNIT_DIR/$NAME.service" ] && grep -qF "$MARKER" "$UNIT_DIR/$NAME.service"; }

check_unit_name() {
    if systemctl cat "$NAME.timer" > /dev/null 2>&1 && ! grep -qsF "$MARKER" "$UNIT_DIR/$NAME.timer"; then
        fail "A timer named $NAME already exists, and this toolkit did not create it." "Choose another NAME in $CONFIG_FILE."
    fi
    ! is_installed || return 0
    if systemctl cat "$NAME.service" > /dev/null 2>&1; then
        fail "A service named $NAME already exists, and this toolkit did not create it." "Choose another NAME in $CONFIG_FILE."
    fi
}

run_checks() {
    [ -d /run/systemd/system ] || fail "This host does not run systemd."
    check_unit_name
    check_folder_safety
    if [ "$TYPE" == program ]; then check_program; else check_docker; fi
    [ -z "${CONF[HEALTH_URL]:-}" ] || type -P curl > /dev/null || fail "HEALTH_URL needs curl, which is not installed."
}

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
        systemctl start "$NAME.service"
    fi
}

service_property() { systemctl show -p "$1" --value "$NAME.service"; }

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
        if [ "$(service_property NRestarts)" -gt 0 ]; then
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
            # The service is on this server, so the variables for the proxy of a company network must not count.
            ! curl --noproxy '*' --fail --silent --location --max-time 5 --output /dev/null "${CONF[HEALTH_URL]}" || return 0
            REASON="${CONF[HEALTH_URL]} did not answer within ${CONF[HEALTH_TIMEOUT]} seconds"
        else
            stable=$((stable + 1))
            # Without a health check, five seconds without a crash have to be enough.
            [ "$stable" -lt 5 ] || return 0
        fi
        sleep 1
    done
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
        echo "The service was removed again. Its log stays available: journalctl -u $NAME" >&2
        return
    fi
    echo "Putting the previous version back" >&2
    if ! write_unit "$UNIT_DIR/$NAME.service" < "$BACKUP/$NAME.service" ||
        { [ -f "$BACKUP/$NAME.timer" ] && ! write_unit "$UNIT_DIR/$NAME.timer" < "$BACKUP/$NAME.timer"; } ||
        ! write_compose_file "$BACKUP/$NAME.yaml"; then
        echo "It could not be written. Copy $BACKUP/$NAME.yaml to $COMPOSE_DIR, the rest to $UNIT_DIR, then run: sudo systemctl daemon-reload" >&2
        BACKUP="" # keep the files
        return
    fi
    if [ "$WAS_ACTIVE" == no ]; then
        systemctl daemon-reload
        echo "It was not running before, so it was not started." >&2
    elif ! start_units; then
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
    [ "$TYPE" != program ] || prepare_account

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

    [ "$(id -u)" -eq 0 ] || fail "This needs root. Run it with sudo."
    [ "$TYPE" == program ] || find_docker
    run_checks
    echo "All checks passed for $NAME ($TYPE)."
    [ "$mode" == install ] || exit 0
    install_units
    print_result || true
}

main "$@"
