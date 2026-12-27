# shellcheck shell=bash
# Everything that is checked before the first change. The old version still runs meanwhile. Changes nothing, apart from
# downloading images that are missing.
# shellcheck disable=SC2034,SC2153 # the scripts that load this file share its variables

# Whoever can change these files decides what the service runs, for Docker with the rights of root.
check_folder_safety() {
    local path parent secrets="$ENV_FILE" unsafe=() foreign=() skip=()
    local -A parents=()
    local paths=("$CONFIG_DIR" "$CONFIG_FILE")
    [ -z "$ENV_FILE" ] || paths+=("$ENV_FILE")
    [ "$TYPE" != program ] || paths+=("$PROGRAM")
    [ "$TYPE" != program ] || [ "$WORKING_FOLDER" == "$CONFIG_DIR" ] || paths+=("$WORKING_FOLDER")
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
    # "dotnet app.dll" or "node server.js" run what is in this folder, so every file in it counts, not only the folder.
    if [ "$TYPE" == program ] && [ -n "${CONF[WORKING_FOLDER]:-}" ]; then
        for path in "${WRITABLE_PATHS[@]}"; do skip+=(-path "$path" -prune -o); done
        mapfile -t -n 5 -O "${#unsafe[@]}" unsafe < <(find "$WORKING_FOLDER" -mindepth 1 "${skip[@]}" ! -type l -perm /022 -print)
        mapfile -t -n 5 -O "${#foreign[@]}" foreign < <(find "$WORKING_FOLDER" -mindepth 1 "${skip[@]}" ! -user 0 -print)
    fi
    if [ "${#unsafe[@]}" -gt 0 ]; then
        fail "Other users can change what this service runs:" "${unsafe[@]}" \
            "Take that right away with: sudo chmod go-w <path>    (with -R for a folder of your program)" "A good place for an application is a folder below /opt."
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
    account_can -x "$WORKING_FOLDER" || fail "The account $ACCOUNT cannot open $WORKING_FOLDER." "Run: sudo chmod o+rx \"$WORKING_FOLDER\""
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

is_installed() { is_ours "$NAME"; }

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
