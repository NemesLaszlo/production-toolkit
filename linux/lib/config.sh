# shellcheck shell=bash
# Reads service.conf and checks every value in it. Changes nothing. The keys: docs/configuration.md
# shellcheck disable=SC2034,SC2153 # the scripts that load this file share its variables

readonly SINGLE_KEYS=" NAME DESCRIPTION TYPE COMMAND WORKING_FOLDER ACCOUNT NATIVE_SERVICE ALLOW_LOW_PORTS IMAGE COMPOSE_FILE\
 SITE_FOLDER HOST_NAME CERTIFICATE\
 ENV_FILE SCHEDULE JOB_TIMEOUT STOP_TIMEOUT RESTART_DELAY NO_RESTART_EXIT_CODE HEALTH_URL HEALTH_TIMEOUT HARDENING "
readonly LIST_KEYS=" ARGUMENT ENV WRITABLE_PATH PORT VOLUME DOCKER_OPTION "

# Reads service.conf into CONF (keys with one value) and LIST_<key> (keys that may repeat). The file is read as text and
# never run as a script. LINUX_<key> replaces <key> here; WINDOWS_<key> is only checked for typing errors. The values are not
# checked yet: validate_config does that.
read_config() {
    local line key value base platform entry number=0
    local -A seen=()
    local -a entries=()

    need_access "$1"
    [ -f "$1" ] || fail "The configuration file $1 does not exist." \
        "Create one with: sudo $TOOLKIT_COMMAND new NAME" "or name another file with --config."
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
}

# Reads the file and checks everything in it.
load_config() {
    read_config "$1"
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
        program) refuse_for "$TYPE" IMAGE COMPOSE_FILE PORT VOLUME DOCKER_OPTION SITE_FOLDER HOST_NAME CERTIFICATE ;;
        docker) refuse_for "$TYPE" COMMAND WORKING_FOLDER COMPOSE_FILE ACCOUNT WRITABLE_PATH NATIVE_SERVICE ALLOW_LOW_PORTS \
            SITE_FOLDER HOST_NAME CERTIFICATE ;;
        compose) refuse_for "$TYPE" COMMAND WORKING_FOLDER IMAGE ACCOUNT WRITABLE_PATH NATIVE_SERVICE ALLOW_LOW_PORTS PORT VOLUME \
            DOCKER_OPTION ARGUMENT ENV SCHEDULE HARDENING SITE_FOLDER HOST_NAME CERTIFICATE ;;
        iis) fail "TYPE=iis works only on Windows." "On Linux, run the application with TYPE=program or TYPE=docker, behind nginx or Apache." ;;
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
    describe_version
}

# compose_images <file>: the images that it names, one in each line
compose_images() {
    sed -nE "s/^[[:space:]]*(-[[:space:]]+)?image:[[:space:]]*[\"']?([^\"'#[:space:]]+).*/\2/p" "$1" | sort -u
}

# Sets RUNS, what "status" and "history" show: the image, or the folder of the version. No other argument, because it can be
# a password.
describe_version() {
    local entry
    case "$TYPE" in
        docker) RUNS="${CONF[IMAGE]}" ;;
        compose) RUNS=$(compose_images "$COMPOSE_FILE" | paste -sd, | sed 's/,/, /g') ;;
        *)
            RUNS="${CONF[COMMAND]}"
            for entry in "${CONF[WORKING_FOLDER]:-}" "${CONF[COMMAND]}" "${LIST_ARGUMENT[@]}"; do
                [[ "$entry" == *releases/* ]] || continue
                RUNS="$entry"
                break
            done ;;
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

    # Where the program starts. dotnet, node, python and java look for their files there.
    WORKING_FOLDER=$(resolve_path "${CONF[WORKING_FOLDER]:-.}")
    require_plain_path "$WORKING_FOLDER"
    [ -d "$WORKING_FOLDER" ] || fail "WORKING_FOLDER $WORKING_FOLDER does not exist."

    ACCOUNT="${CONF[ACCOUNT]:-$NAME}"
    [[ "$ACCOUNT" =~ ^[a-z_][a-z0-9_.-]{0,31}$ ]] || fail "ACCOUNT '$ACCOUNT' is not a valid account name."
    WRITABLE_PATHS=()
    for entry in "${LIST_WRITABLE_PATH[@]}"; do
        path=$(resolve_path "$entry")
        require_plain_path "$path"
        # With write access there, the service could replace its own program or settings.
        [[ "$path" != / && "$CONFIG_FILE" != "$path"/* && "$PROGRAM" != "$path"/* && "$WORKING_FOLDER/" != "$path"/* ]] ||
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
