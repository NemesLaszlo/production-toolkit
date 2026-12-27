#!/usr/bin/env bash
# Creates the folder of an application with a service.conf that is strict and explained, and a file for its secrets.
# Installs nothing, and never overwrites a file.
#
#   sudo ./new.sh NAME                                               asks what it needs to know
#   sudo ./new.sh NAME --image ghcr.io/me/my-app:1.2.3 [option...]   a Docker image
#   sudo ./new.sh NAME --program releases/1.0.0/my-app [option...]   a program, also .dll, .jar, .js and .py
#   sudo ./new.sh NAME --compose [option...]                         several containers, described in compose.yaml
#
#   --port 8080:80     the port on this server, and the one of the application. One number is both; "none" for no port.
#                      8080 if it is not given
#   --health /health   the address that answers when the application works. / if it is not given; "none" for no check
#   --data /data       the folder in the container that has to survive an update. For a program: ./data
#   --folder DIR       /opt/NAME if it is not given
set -euo pipefail

TOOLKIT_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$TOOLKIT_DIR/lib/common.sh"

# ask <question> <default>: sets REPLY
ask() {
    read -r -p "$1${2:+ [$2]}: " REPLY || fail "No answer."
    REPLY=$(trim "${REPLY:-$2}")
}

ask_everything() {
    echo "What is $NAME?"
    echo "  1  a Docker image"
    echo "  2  a program, such as a published .NET, Node.js, Python or Java application"
    echo "  3  several containers, described in a compose.yaml"
    ask "1, 2 or 3" 1
    case "$REPLY" in
        1) TYPE=docker; ask "Image with its version, such as ghcr.io/me/$NAME:1.2.3" ""; WHAT="$REPLY" ;;
        2) TYPE=program; ask "What starts it, seen from $FOLDER" "releases/1.0.0/$NAME"; WHAT="$REPLY" ;;
        3) TYPE=compose ;;
        *) fail "'$REPLY' is not 1, 2 or 3." ;;
    esac
    ask "Port on this server, or SERVER:APPLICATION such as 8080:80, or none" 8080
    PORT="$REPLY"
    if [ "$PORT" != none ]; then
        ask "Address that answers when it works, or none" /
        HEALTH="$REPLY"
    fi
    if [ "$TYPE" != compose ]; then
        ask "Folder with its data, or none" none
        [ "$REPLY" == none ] || DATA="$REPLY"
    fi
}

check_answers() {
    local value tag
    for value in "$WHAT" "$PORT" "$HEALTH" "$DATA"; do
        [[ "$value" != *[[:cntrl:]]* ]] || fail "Control characters are not allowed."
    done
    if [ "$PORT" == none ]; then
        HEALTH=none
    else
        [[ "$PORT" == *:* ]] || PORT="$PORT:$PORT"
        [[ "$PORT" =~ ^[0-9]{1,5}:[0-9]{1,5}$ ]] || fail "'$PORT' is not a port such as 8080 or 8080:80."
        PORT="$((10#${PORT%:*})):$((10#${PORT#*:}))" # 08080 is 8080
        for value in "${PORT%:*}" "${PORT#*:}"; do
            ((value >= 1 && value <= 65535)) || fail "$value is not a port: 1 to 65535."
        done
        [ "$TYPE" != program ] || [ "${PORT%:*}" == "${PORT#*:}" ] || fail "A program listens on the port of the server itself. Give one number: --port ${PORT%:*}"
    fi
    [[ "$HEALTH" == none || "$HEALTH" =~ ^/[^[:space:]]*$ ]] || fail "'$HEALTH' is not an address on this server such as /health."
    case "$TYPE" in
        docker)
            [[ "$WHAT" =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]*$ ]] || fail "'$WHAT' is not the name of an image such as ghcr.io/me/$NAME:1.2.3"
            tag="${WHAT##*/}"
            [[ "$tag" == *[:@]*[0-9]* ]] || fail "$WHAT names no fixed version." \
                "Give one, such as $(image_name "$WHAT"):1.2.3. With \"latest\" nobody can say what runs, and going back is not possible."
            [[ -z "$DATA" || "$DATA" =~ ^/[^:,[:space:]]+$ ]] || fail "'$DATA' is not a folder in the container such as /data." ;;
        program)
            WHAT="${WHAT#./}"
            [ -n "$WHAT" ] || fail "Name what starts the program, such as releases/1.0.0/$NAME"
            DATA="${DATA#./}"
            [[ -z "$DATA" || "$DATA" =~ ^[^:,%\$\"\'\\]+$ ]] || fail "'$DATA' is not a folder such as ./data." ;;
        compose) [ -z "$DATA" ] || fail "--data cannot be used with --compose: compose.yaml names the volumes." ;;
    esac
}

section() { printf '\n# ---- %s\n' "$1"; }

# A path below the folder of service.conf starts with ./
local_path() { case "$1" in /*) echo "$1" ;; *) echo "./$1" ;; esac; }

# data_variable <path>: tells the application where its data folder is
data_variable() {
    echo "# Where the application finds this folder. Another name is fine, if your code reads another one."
    echo "ENV=DATA_FOLDER=$1"
}

write_docker() {
    section "What runs"
    echo "# Always a fixed version. \"toolkit.sh update $NAME 1.2.4\" changes it here."
    echo "IMAGE=$WHAT"
    if [ "$PORT" != none ]; then
        section "Network"
        echo "# Port ${PORT%:*} of this server leads to port ${PORT#*:} of the application. 127.0.0.1: only this server can reach it."
        echo "# A reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md"
        echo "PORT=127.0.0.1:$PORT"
    fi
    section "Data"
    echo "# NAME:FOLDER keeps a folder of the container in a Docker volume. Everything else is gone after an update."
    if [ -n "$DATA" ]; then echo "VOLUME=$NAME-data:$DATA"; data_variable "$DATA"; else echo "#VOLUME=$NAME-data:/data"; fi
    echo "# A file from here, which the application can only read"
    echo "#VOLUME=./settings.json:/app/settings.json:ro"
    section "Protection. Each line, and what to do when the application needs more: docs/hardening.md"
    echo "# No special rights of root"
    echo "DOCKER_OPTION=--cap-drop=ALL"
    echo "# It can only write to its volumes and to /tmp"
    echo "DOCKER_OPTION=--read-only"
    echo "DOCKER_OPTION=--tmpfs=/tmp"
    echo "# The most memory and processes that it may use. \"docker stats\" shows what it needs."
    echo "DOCKER_OPTION=--memory=1g"
    echo "DOCKER_OPTION=--pids-limit=500"
    echo "# When the image starts as root: a user and group of its own"
    echo "#DOCKER_OPTION=--user=10001:10001"
}

write_program() {
    local file="${WHAT##*/}" folder="" port_line="ENV=PORT=${PORT%:*}"
    [[ "$WHAT" != */* ]] || folder="${WHAT%/*}"
    section "What runs"
    echo "# Each version has a folder of its own. \"toolkit.sh update $NAME 1.1.0\" changes releases/... here."
    [ -z "$folder" ] || echo "WORKING_FOLDER=$(local_path "$folder")"
    case "$file" in
        *.dll) printf '%s\n' COMMAND=dotnet "ARGUMENT=$file"; port_line="ENV=ASPNETCORE_URLS=http://127.0.0.1:${PORT%:*}" ;;
        *.jar) printf '%s\n' COMMAND=java ARGUMENT=-jar "ARGUMENT=$file"; port_line="ENV=SERVER_PORT=${PORT%:*}"$'\n'"ENV=SERVER_ADDRESS=127.0.0.1" ;;
        *.js | *.mjs | *.cjs) printf '%s\n' COMMAND=node "ARGUMENT=$file" ;;
        *.py) printf '%s\n' COMMAND=python3 "ARGUMENT=$file" ;;
        *) echo "COMMAND=$(local_path "$WHAT")" ;;
    esac
    echo "# More arguments, one in each line, without quotes"
    echo "#ARGUMENT=--verbose"
    if [ "$PORT" != none ]; then
        section "Network"
        echo "# How the application learns its port. Many read PORT, ASP.NET Core reads ASPNETCORE_URLS, Spring Boot SERVER_PORT."
        echo "# It should listen on 127.0.0.1 only: a reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md"
        echo "$port_line"
    fi
    section "Data"
    echo "# It runs as its own account, $NAME, and can write only to these folders and to /var/lib/$NAME"
    if [ -n "$DATA" ]; then
        echo "WRITABLE_PATH=$(local_path "$DATA")"
        data_variable "$(cd "$FOLDER" && realpath -ms -- "$DATA")"
    else
        echo "#WRITABLE_PATH=./data"
    fi
}

write_compose() {
    section "What runs"
    echo "# The containers, their ports, volumes and limits are in this file. A strict one to start from:"
    echo "# examples/production/compose.yaml"
    echo "COMPOSE_FILE=compose.yaml"
}

write_config() {
    echo "# How $NAME runs on this server. After a change: sudo $TOOLKIT_COMMAND install $target"
    echo "# All keys: docs/configuration.md"
    echo
    echo "NAME=$NAME"
    echo "DESCRIPTION=$NAME"
    echo "TYPE=$TYPE"
    "write_$TYPE"
    section "Settings"
    if [ "$TYPE" != compose ]; then
        echo "# Not secret, one in each line"
        echo "#ENV=LOG_LEVEL=info"
    fi
    echo "# Secret, such as passwords. Only root can read this file."
    echo "ENV_FILE=./$NAME.env"
    section "Start and stop"
    if [ "$HEALTH" != none ]; then
        echo "# The installer waits for an answer here. When none comes, it puts the previous version back."
        echo "HEALTH_URL=http://127.0.0.1:${PORT%:*}$HEALTH"
    else
        echo "# With an address that answers when the application works, an update that fails is noticed and taken back."
        echo "#HEALTH_URL=http://127.0.0.1:8080/health"
    fi
    echo "# The most seconds until it answers, and the most that it gets to finish its work when it stops"
    echo "HEALTH_TIMEOUT=60"
    echo "STOP_TIMEOUT=30"
}

main() {
    local config target parent
    NAME="" TYPE="" WHAT="" PORT="" HEALTH="" DATA="" FOLDER=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --image | --program | --port | --health | --data | --folder)
                [ "$#" -ge 2 ] || fail "$1 needs a value."
                case "$1" in
                    --image | --program)
                        [ -z "$TYPE" ] || fail "Give only one of --image, --program and --compose."
                        TYPE=program WHAT="$2"
                        [ "$1" == --program ] || TYPE=docker ;;
                    --port) PORT="$2" ;;
                    --health) HEALTH="${2:-none}" ;;
                    --data) DATA="$2" ;;
                    --folder) FOLDER="$2" ;;
                esac
                shift ;;
            --compose)
                [ -z "$TYPE" ] || fail "Give only one of --image, --program and --compose."
                TYPE=compose ;;
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            -*) fail "Unknown option $1." "See: $0 --help" ;;
            *)
                [ -z "$NAME" ] || fail "Only one name is possible, not '$NAME' and '$1'."
                NAME="$1" ;;
        esac
        shift
    done
    [ -n "$NAME" ] || fail "Give the service a name: $0 my-app"
    require_name "$NAME"
    FOLDER=$(realpath -ms -- "${FOLDER:-/opt/$NAME}")
    [[ "$FOLDER" != *[\"\'\\\$%:,]* && "$FOLDER" != *[[:cntrl:]]* ]] || fail "The path $FOLDER contains a character that cannot be used safely: \" ' \\ \$ % : or a comma."
    config="$FOLDER/service.conf"
    # A name is only looked up below /opt.
    target="$NAME"
    [ "$FOLDER" == "/opt/$NAME" ] || target="$FOLDER"
    [[ "$target" != *" "* ]] || target="\"$target\""
    [ ! -e "$config" ] || fail "$config exists already. It was not changed." "Edit it, and then run: sudo $TOOLKIT_COMMAND install $target"
    # Before the questions, and not after them
    parent="$FOLDER"
    until [ -d "$parent" ]; do parent=$(dirname "$parent"); done
    [ -w "$parent" ] || fail "$FOLDER cannot be written. Run it with sudo."
    if [ -z "$TYPE" ]; then
        [ -t 0 ] || fail "Say what $NAME is: --image IMAGE, --program FILE or --compose." "See: $0 --help"
        ask_everything
    fi
    : "${PORT:=8080}" "${HEALTH:=/}"
    check_answers

    # Whoever can change these files decides what root starts, so nobody else may.
    umask 022
    mkdir -p -- "$FOLDER" 2> /dev/null && [ -w "$FOLDER" ] || fail "$FOLDER cannot be written. Run it with sudo."
    # noclobber: also when the file has appeared a moment ago, or is a link
    set -o noclobber
    [ -e "$FOLDER/$NAME.env" ] ||
        (umask 077 && echo "# Secrets of $NAME, one NAME=value in each line, without quotes. Never put this file into Git." > "$FOLDER/$NAME.env")
    write_config > "$config"

    echo "Created $config"
    echo "    and $FOLDER/$NAME.env for its passwords"
    echo
    echo "Next:"
    [ "$TYPE" != program ] || echo "  Copy the program to  $FOLDER/${WHAT%/*}"
    [ "$TYPE" != compose ] || echo "  Copy your compose.yaml to  $FOLDER"
    echo "  Look at it:          sudo nano $config"
    echo "  Check, no change:    sudo $TOOLKIT_COMMAND check $target"
    echo "  Start it:            sudo $TOOLKIT_COMMAND install $target"
}

main "$@"
