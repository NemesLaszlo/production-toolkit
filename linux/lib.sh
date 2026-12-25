# shellcheck shell=bash
# Shared by install.sh and uninstall.sh: reads service.conf, checks it, and renders the systemd units.
# Nothing in this file changes the system.

readonly MARKER="# Managed by service-deployment-toolkit"
readonly LABEL="service-deployment-toolkit.service"
# The description of a system account that install.sh created
# shellcheck disable=SC2034 # install.sh and uninstall.sh use it
readonly ACCOUNT_COMMENT="service-deployment-toolkit"
# The Compose files of installed projects. A service runs with what was installed, and not with a file that somebody edits.
readonly COMPOSE_DIR=/etc/service-deployment-toolkit

readonly SINGLE_KEYS=" NAME DESCRIPTION TYPE COMMAND ACCOUNT NATIVE_SERVICE ALLOW_LOW_PORTS IMAGE COMPOSE_FILE\
 ENV_FILE SCHEDULE JOB_TIMEOUT STOP_TIMEOUT RESTART_DELAY NO_RESTART_EXIT_CODE HEALTH_URL HEALTH_TIMEOUT HARDENING "
readonly LIST_KEYS=" ARGUMENT ENV WRITABLE_PATH PORT VOLUME DOCKER_OPTION "

# Prints an error with optional hints and stops. Exit code 2 means: a check failed and nothing was changed.
fail() {
    local hint
    echo "ERROR: $1" >&2
    shift
    for hint in "$@"; do echo "  $hint" >&2; done
    exit 2
}

trim() {
    local text="$1"
    text="${text#"${text%%[![:space:]]*}"}"
    printf '%s' "${text%"${text##*[![:space:]]}"}"
}

# ---------------------------------------------------------------------------------------------------------------------
# service.conf
# ---------------------------------------------------------------------------------------------------------------------

# Reads service.conf into CONF (keys with one value) and LIST_<key> (keys that may repeat). The file is read as text and
# never run as a script. LINUX_<key> replaces <key> here; WINDOWS_<key> is only checked for typing errors.
load_config() {
    local line key value base platform entry number=0
    local -A seen=()
    local -a entries=()

    [ -f "$1" ] || fail "The configuration file $1 does not exist." \
        "Start with service.conf.example, or name another file with --config."
    CONFIG_DIR=$(cd "$(dirname "$1")" && pwd -P)
    CONFIG_FILE="$CONFIG_DIR/$(basename "$1")"
    declare -gA CONF=()
    declare -ga LIST_ARGUMENT=() LIST_ENV=() LIST_WRITABLE_PATH=() LIST_PORT=() LIST_VOLUME=() LIST_DOCKER_OPTION=()

    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        # Files that were edited on Windows can start with a byte order mark and end their lines with CR.
        [ "$number" -ne 1 ] || line="${line#$'\xef\xbb\xbf'}"
        line=$(trim "${line%$'\r'}")
        case "$line" in '' | '#'*) continue ;; esac
        [[ "$line" == *=* ]] || fail "$CONFIG_FILE, line $number: expected KEY=value."
        key=$(trim "${line%%=*}")
        value=$(trim "${line#*=}")
        [[ "$value" != *[[:cntrl:]]* ]] || fail "$CONFIG_FILE, line $number: control characters are not allowed."
        platform=""
        base="$key"
        case "$key" in
            LINUX_*) platform=LINUX base="${key#LINUX_}" ;;
            WINDOWS_*) platform=WINDOWS base="${key#WINDOWS_}" ;;
        esac
        if [[ "$SINGLE_KEYS" == *" $base "* ]]; then
            [ -z "${seen[$key]:-}" ] || fail "$CONFIG_FILE, line $number: $key is set twice."
        elif [[ "$LIST_KEYS" != *" $base "* ]]; then
            fail "$CONFIG_FILE, line $number: unknown key $key." "All keys are listed in docs/configuration.md."
        fi
        seen[$key]=1
        [ "$platform" == WINDOWS ] || entries+=("$platform|$base|$value")
    done < "$CONFIG_FILE"

    for entry in "${entries[@]}"; do
        platform="${entry%%|*}"
        entry="${entry#*|}"
        base="${entry%%|*}"
        value="${entry#*|}"
        # LINUX_<key> wins, whatever the order of the lines.
        [ -n "$platform" ] || [ -z "${seen[LINUX_$base]:-}" ] || continue
        if [[ "$LIST_KEYS" == *" $base "* ]]; then
            local -n list="LIST_$base"
            [ -z "$value" ] || list+=("$value")
            unset -n list
        else
            CONF[$base]="$value"
        fi
    done
    validate_config
}

require_yes_no() {
    case "${CONF[$1]}" in yes | no) ;; *) fail "$1 must be yes or no, not '${CONF[$1]}'." ;; esac
}

require_number() {
    [[ "${CONF[$1]}" =~ ^[0-9]{1,6}$ ]] || fail "$1 must be a whole number, not '${CONF[$1]}'."
    CONF[$1]=$((10#${CONF[$1]}))
}

# refuse_for <type> <key...>: a key without effect is an error, because somebody expects it to do something.
refuse_for() {
    local type="$1" key
    shift
    for key in "$@"; do
        if [[ "$LIST_KEYS" == *" $key "* ]]; then
            # shellcheck disable=SC2178
            local -n list="LIST_$key"
            [ "${#list[@]}" -eq 0 ] || fail "$key cannot be used with TYPE=$type."
            unset -n list
        else
            [ -z "${CONF[$key]:-}" ] || fail "$key cannot be used with TYPE=$type."
        fi
    done
}

# Paths go into unit files and docker arguments, where these characters have a meaning of their own.
require_plain_path() {
    case "$1" in
        *[\"\'\\\$%:,]*) fail "The path $1 contains a character that cannot be used safely: \" ' \\ \$ % : or a comma." ;;
    esac
}

# A path from service.conf. A relative one starts at the folder of service.conf.
resolve_path() {
    case "$1" in
        /*) realpath -ms -- "$1" ;;
        *) realpath -ms -- "$CONFIG_DIR/$1" ;;
    esac
}

validate_config() {
    local key entry
    NAME="${CONF[NAME]:-}"
    TYPE="${CONF[TYPE]:-}"
    [[ "$NAME" =~ ^[a-z][a-z0-9-]{0,30}$ ]] ||
        fail "NAME must be 1 to 31 lower-case letters, digits or hyphens and start with a letter. It is '$NAME'."
    case "$TYPE" in
        program) refuse_for "$TYPE" IMAGE COMPOSE_FILE PORT VOLUME DOCKER_OPTION ;;
        docker) refuse_for "$TYPE" COMMAND COMPOSE_FILE ACCOUNT WRITABLE_PATH NATIVE_SERVICE ALLOW_LOW_PORTS ;;
        compose) refuse_for "$TYPE" COMMAND IMAGE ACCOUNT WRITABLE_PATH NATIVE_SERVICE ALLOW_LOW_PORTS PORT VOLUME \
            DOCKER_OPTION ARGUMENT ENV SCHEDULE HARDENING ;;
        *) fail "TYPE must be program, docker or compose, not '$TYPE'." ;;
    esac

    # systemd would join the next line to this one.
    [[ "${CONF[DESCRIPTION]:-}" != *\\ ]] || fail "DESCRIPTION must not end with a backslash."
    : "${CONF[DESCRIPTION]:=$NAME}" "${CONF[NATIVE_SERVICE]:=no}" "${CONF[ALLOW_LOW_PORTS]:=no}" "${CONF[HARDENING]:=yes}"
    : "${CONF[STOP_TIMEOUT]:=30}" "${CONF[RESTART_DELAY]:=5}" "${CONF[NO_RESTART_EXIT_CODE]:=78}"
    : "${CONF[HEALTH_TIMEOUT]:=60}" "${CONF[JOB_TIMEOUT]:=0}" "${CONF[COMPOSE_FILE]:=compose.yaml}"
    for key in NATIVE_SERVICE ALLOW_LOW_PORTS HARDENING; do require_yes_no "$key"; done
    for key in STOP_TIMEOUT RESTART_DELAY NO_RESTART_EXIT_CODE HEALTH_TIMEOUT JOB_TIMEOUT; do require_number "$key"; done
    [[ "${CONF[NO_RESTART_EXIT_CODE]}" -ge 1 && "${CONF[NO_RESTART_EXIT_CODE]}" -le 255 ]] ||
        fail "NO_RESTART_EXIT_CODE must be between 1 and 255."

    require_plain_path "$CONFIG_FILE"
    for entry in "${LIST_ENV[@]}"; do
        # Without the value in the message: it can be a password.
        [[ "$entry" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || fail "Every ENV line must look like ENV=NAME=value."
    done
    ENV_FILE=""
    if [ -n "${CONF[ENV_FILE]:-}" ]; then
        ENV_FILE=$(resolve_path "${CONF[ENV_FILE]}")
        require_plain_path "$ENV_FILE"
        [ -f "$ENV_FILE" ] || fail "ENV_FILE $ENV_FILE does not exist."
    fi
    if [ -n "${CONF[HEALTH_URL]:-}" ]; then
        [[ "${CONF[HEALTH_URL]}" =~ ^https?://[^[:space:]]+$ ]] || fail "HEALTH_URL must start with http:// or https://."
        [ -z "${CONF[SCHEDULE]:-}" ] || fail "HEALTH_URL cannot be used with SCHEDULE: a job does not run all the time."
    fi
    [ "${CONF[JOB_TIMEOUT]}" -eq 0 ] || [ -n "${CONF[SCHEDULE]:-}" ] || fail "JOB_TIMEOUT needs SCHEDULE."
    parse_schedule
    case "$TYPE" in
        program) validate_program ;;
        docker) validate_docker ;;
        compose)
            COMPOSE_FILE=$(resolve_path "${CONF[COMPOSE_FILE]}")
            require_plain_path "$COMPOSE_FILE"
            [ -f "$COMPOSE_FILE" ] || fail "COMPOSE_FILE $COMPOSE_FILE does not exist."
            ;;
    esac
}

validate_program() {
    local entry path command="${CONF[COMMAND]:-}"
    [ -n "$command" ] || fail "TYPE=program needs COMMAND."
    [ "${CONF[NATIVE_SERVICE]}" == no ] || [ -z "${CONF[SCHEDULE]:-}" ] || fail "NATIVE_SERVICE=yes cannot be used with SCHEDULE."
    case "$command" in
        */*) PROGRAM=$(resolve_path "$command") ;;
        *)
            PROGRAM=$(PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin type -P "$command") ||
                fail "COMMAND $command was not found in the system folders." \
                    "For a program next to service.conf write COMMAND=./$command"
            ;;
    esac
    require_plain_path "$PROGRAM"
    [ -f "$PROGRAM" ] || fail "COMMAND $PROGRAM does not exist."
    [ -x "$PROGRAM" ] || fail "COMMAND $PROGRAM is not executable." "Run: sudo chmod +x \"$PROGRAM\""

    ACCOUNT="${CONF[ACCOUNT]:-$NAME}"
    [[ "$ACCOUNT" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] || fail "ACCOUNT '$ACCOUNT' is not a valid account name."
    WRITABLE_PATHS=()
    for entry in "${LIST_WRITABLE_PATH[@]}"; do
        path=$(resolve_path "$entry")
        require_plain_path "$path"
        # With write access there, the service could replace its own program or settings.
        [[ "$path" != / && "$CONFIG_FILE" != "$path"/* && "$PROGRAM" != "$path"/* ]] ||
            fail "WRITABLE_PATH $path contains the program or service.conf." \
                "Name a folder that holds only data, such as WRITABLE_PATH=./data"
        [ ! -L "$path" ] || fail "WRITABLE_PATH $path is a symbolic link. Name the folder it points to."
        [ ! -e "$path" ] || [ -d "$path" ] || fail "WRITABLE_PATH $path is not a folder."
        WRITABLE_PATHS+=("$path")
    done
}

validate_docker() {
    local entry source
    [ -n "${CONF[IMAGE]:-}" ] || fail "TYPE=docker needs IMAGE."
    [[ "${CONF[IMAGE]}" =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]*$ ]] || fail "IMAGE '${CONF[IMAGE]}' is not a valid image name."
    for entry in "${LIST_PORT[@]}"; do
        [[ "$entry" =~ ^([0-9.]+:|\[[0-9a-fA-F:]+\]:)?[0-9-]+:[0-9-]+(/(tcp|udp))?$ ]] ||
            fail "PORT '$entry' must look like 8080:80 or 127.0.0.1:8080:80."
    done
    for entry in "${LIST_DOCKER_OPTION[@]}"; do
        [[ "$entry" == -* ]] || fail "DOCKER_OPTION '$entry' must start with a hyphen." \
            "Write the option and its value in one line: DOCKER_OPTION=--memory=512m"
        case "$entry" in
            --name | --name=* | --rm | --rm=* | --restart | --restart=* | --detach | --detach=* | "--label=$LABEL"* | --label-file*)
                fail "DOCKER_OPTION $entry is not possible, because the toolkit manages it." ;;
        esac
        # Short options can be joined: -itd is -i, -t and -d.
        [[ ! "$entry" =~ ^-[itPq]*[dl] ]] || fail "DOCKER_OPTION $entry is not possible, because the toolkit manages it." \
            "For a label of your own, write DOCKER_OPTION=--label=name=value"
    done
    VOLUMES=()
    for entry in "${LIST_VOLUME[@]}"; do
        [[ "$entry" == *:/* ]] || fail "VOLUME '$entry' must look like name:/path or ./file:/path."
        source="${entry%%:*}"
        case "$source" in
            /* | .*)
                source=$(resolve_path "$source")
                require_plain_path "$source"
                # Docker would create a missing file as an empty folder, and the application would fail in a confusing way.
                [ -e "$source" ] || fail "VOLUME $source does not exist on this host."
                ;;
            *)
                [[ "$source" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] ||
                    fail "VOLUME '$entry': '$source' is not a volume name. A path starts with ./ or /."
                ;;
        esac
        VOLUMES+=("$source:${entry#*:}")
    done
}

# Turns SCHEDULE into the lines of a timer. The same words give a Task Scheduler trigger on Windows.
parse_schedule() {
    local schedule="${CONF[SCHEDULE]:-}" unit=min
    local time='([01][0-9]|2[0-3]):([0-5][0-9])' day='(Mon|Tue|Wed|Thu|Fri|Sat|Sun)'
    TIMER_LINES=""
    [ -n "$schedule" ] || return 0
    if [[ "$schedule" =~ ^daily\ $time$ ]]; then
        TIMER_LINES="OnCalendar=*-*-* ${BASH_REMATCH[1]}:${BASH_REMATCH[2]}:00"$'\n'"Persistent=true"
    elif [[ "$schedule" =~ ^weekly\ ($day(,$day)*)\ $time$ ]]; then
        TIMER_LINES="OnCalendar=${BASH_REMATCH[1]} *-*-* ${BASH_REMATCH[5]}:${BASH_REMATCH[6]}:00"$'\n'"Persistent=true"
    elif [[ "$schedule" =~ ^every\ (([1-9][0-9]{0,2})m|([1-9][0-9]?)h)$ ]]; then
        [ -n "${BASH_REMATCH[2]}" ] || unit=h
        unit="${BASH_REMATCH[2]}${BASH_REMATCH[3]}$unit"
        TIMER_LINES="OnActiveSec=$unit"$'\n'"OnUnitActiveSec=$unit"
    else
        fail "SCHEDULE '$schedule' is not understood." "Use one of: daily 03:00 | weekly Mon,Thu 03:00 | every 15m | every 6h"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# systemd units
# ---------------------------------------------------------------------------------------------------------------------

# One word of an Environment, ReadWritePaths or Exec line. In a unit file, % starts a placeholder.
unit_quote() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    printf '"%s"' "${text//%/%%}"
}

# A whole command for an Exec line, where $ starts a variable as well.
exec_line() {
    local word out=""
    for word in "$@"; do
        word=$(unit_quote "$word")
        out+=" ${word//\$/\$\$}"
    done
    printf '%s' "${out# }"
}

systemd_version() { systemctl --version | awk 'NR == 1 { print int($2) }'; }

# Docker from a package runs as docker.service, Docker from a snap as snap.docker.dockerd.service.
docker_unit() {
    if ! systemctl cat docker.service > /dev/null 2>&1 && systemctl cat snap.docker.dockerd.service > /dev/null 2>&1; then
        echo snap.docker.dockerd.service
    else
        echo docker.service
    fi
}

# Sets DOCKER_ARGS, everything after the word docker.
build_docker_args() {
    local entry
    DOCKER_ARGS=(run --name "$NAME" --label "$LABEL=$NAME" --stop-timeout "${CONF[STOP_TIMEOUT]}" --log-driver local)
    # Docker from a snap cannot start containers with this option.
    if [ "${CONF[HARDENING]}" == yes ] && [ "$(docker_unit)" == docker.service ]; then
        DOCKER_ARGS+=(--security-opt no-new-privileges)
    fi
    for entry in "${LIST_PORT[@]}"; do DOCKER_ARGS+=(--publish "$entry"); done
    for entry in "${VOLUMES[@]}"; do DOCKER_ARGS+=(--volume "$entry"); done
    [ -z "$ENV_FILE" ] || DOCKER_ARGS+=(--env-file "$ENV_FILE")
    for entry in "${LIST_ENV[@]}"; do DOCKER_ARGS+=(--env "$entry"); done
    DOCKER_ARGS+=("${LIST_DOCKER_OPTION[@]}" "${CONF[IMAGE]}" "${LIST_ARGUMENT[@]}")
}

# build_compose_command <file>: sets COMPOSE, the start of every docker compose command. Paths in the file are relative to
# the folder of the original, wherever the copy is.
build_compose_command() {
    COMPOSE=("$DOCKER_BIN" compose --project-name "$NAME" --project-directory "$(dirname "$COMPOSE_FILE")" --file "$1")
    [ -z "$ENV_FILE" ] || COMPOSE+=(--env-file "$ENV_FILE")
}

render_hardening() {
    [ "${CONF[HARDENING]}" == yes ] || return 0
    printf '%s\n' NoNewPrivileges=yes PrivateTmp=yes PrivateDevices=yes ProtectSystem=strict ProtectHome=read-only \
        ProtectControlGroups=yes ProtectKernelModules=yes ProtectKernelTunables=yes LockPersonality=yes \
        RestrictNamespaces=yes RestrictSUIDSGID=yes "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK" \
        ProtectClock=yes ProtectHostname=yes ProtectKernelLogs=yes ProtectProc=invisible RestrictRealtime=yes \
        SystemCallArchitectures=native SystemCallFilter=@system-service SystemCallErrorNumber=EPERM
    # Removes the shared memory of the account at every stop. In an account that others use too, theirs would be gone.
    [ -n "${CONF[ACCOUNT]:-}" ] || echo RemoveIPC=yes
    if [ "$ACCOUNT" == root ]; then
        return 0
    elif [ "${CONF[ALLOW_LOW_PORTS]}" == yes ]; then
        echo "CapabilityBoundingSet=CAP_NET_BIND_SERVICE"
    else
        echo "CapabilityBoundingSet="
    fi
}

render_program() {
    local entry type=exec
    [ "$(systemd_version)" -ge 240 ] || type=simple
    [ "${CONF[NATIVE_SERVICE]}" == no ] || type=notify
    [ -z "$TIMER_LINES" ] || type=oneshot
    echo "Type=$type"
    echo "User=$ACCOUNT"
    echo "WorkingDirectory=$CONFIG_DIR"
    echo "ExecStart=$(exec_line "$PROGRAM" "${LIST_ARGUMENT[@]}")"
    for entry in "${LIST_ENV[@]}"; do echo "Environment=$(unit_quote "$entry")"; done
    [ -z "$ENV_FILE" ] || echo "EnvironmentFile=$ENV_FILE"
    # /var/lib/<name>, which belongs to the account. The program finds the path in the variable STATE_DIRECTORY.
    echo "StateDirectory=$NAME"
    echo "StateDirectoryMode=0750"
    echo "UMask=0027"
    [ "${CONF[ALLOW_LOW_PORTS]}" == no ] || echo "AmbientCapabilities=CAP_NET_BIND_SERVICE"
    render_hardening
    for entry in "${WRITABLE_PATHS[@]}"; do echo "ReadWritePaths=$(unit_quote "$entry")"; done
}

render_docker() {
    local containers="'$DOCKER_BIN' ps --all --quiet --filter label=$LABEL=$NAME" stop remove
    build_docker_args
    # Found by the label and not by the name, so that a container of somebody else is never touched. The removal is a
    # step of its own, because "docker run --rm" removes a container only some time after its end, and a quick restart
    # would find the name still taken.
    stop="-$(exec_line /bin/sh -c "$containers | xargs -r '$DOCKER_BIN' stop -t ${CONF[STOP_TIMEOUT]}")"
    remove="-$(exec_line /bin/sh -c "$containers | xargs -r '$DOCKER_BIN' rm --force --volumes")"
    [ -z "$TIMER_LINES" ] || echo "Type=oneshot"
    echo "ExecStartPre=$remove"
    echo "ExecStart=$(exec_line "$DOCKER_BIN" "${DOCKER_ARGS[@]}")"
    # systemd skips ExecStop when a job runs into its time limit, so the stop is repeated here.
    echo "ExecStop=$stop"
    echo "ExecStopPost=$stop"
    echo "ExecStopPost=$remove"
}

render_compose() {
    build_compose_command "$COMPOSE_DIR/$NAME.yaml"
    echo "WorkingDirectory=$CONFIG_DIR"
    echo "ExecStart=$(exec_line "${COMPOSE[@]}" up --remove-orphans --timeout "${CONF[STOP_TIMEOUT]}")"
    echo "ExecStop=-$(exec_line "${COMPOSE[@]}" down --timeout "${CONF[STOP_TIMEOUT]}")"
}

# Prints the service unit.
render_service() {
    local requires=""
    [ "$TYPE" == program ] || requires=$(docker_unit)
    echo "$MARKER"
    echo "# Source: $CONFIG_FILE"
    echo "# The next install overwrites this file. Put your own additions into: systemctl edit $NAME"
    echo "[Unit]"
    echo "Description=${CONF[DESCRIPTION]//%/%%}"
    echo "Wants=network-online.target"
    echo "After=network-online.target${requires:+ $requires}"
    [ -z "$requires" ] || echo "Requires=$requires"
    # Otherwise systemd gives up after a few quick failures and leaves the service down.
    [ -n "$TIMER_LINES" ] || echo "StartLimitIntervalSec=0"
    echo
    echo "[Service]"
    "render_$TYPE"
    echo "SyslogIdentifier=$NAME"
    # Longer than the time the application gets, so that systemd does not cut its shutdown short.
    echo "TimeoutStopSec=$((CONF[STOP_TIMEOUT] + 15))"
    if [ -n "$TIMER_LINES" ]; then
        if [ "${CONF[JOB_TIMEOUT]}" -eq 0 ]; then echo "TimeoutStartSec=infinity"; else echo "TimeoutStartSec=${CONF[JOB_TIMEOUT]}min"; fi
        return 0
    fi
    echo "Restart=always"
    echo "RestartSec=${CONF[RESTART_DELAY]}"
    echo "RestartPreventExitStatus=${CONF[NO_RESTART_EXIT_CODE]}"
    # What Java, Docker and Compose return after an ordinary stop.
    echo "SuccessExitStatus=130 143"
    echo
    echo "[Install]"
    echo "WantedBy=multi-user.target"
}

# Prints the timer unit of a scheduled job.
render_timer() {
    echo "$MARKER"
    echo "# Source: $CONFIG_FILE"
    echo "[Unit]"
    echo "Description=${CONF[DESCRIPTION]//%/%%} (${CONF[SCHEDULE]})"
    echo
    echo "[Timer]"
    echo "$TIMER_LINES"
    # The default of one minute is confusing for a job with a fixed time.
    echo "AccuracySec=1s"
    echo
    echo "[Install]"
    echo "WantedBy=timers.target"
}
