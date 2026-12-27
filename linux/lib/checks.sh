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
        echo "  That is fine for an administrator. Otherwise run: sudo chown root <path>"
    fi
    if [ -n "$secrets" ] && [ -n "$(find -L "$secrets" -maxdepth 0 \( -perm /004 -o -perm /040 ! -group root \))" ]; then
        echo "NOTE: other users of this host can read $secrets. If it holds secrets, run: sudo chmod 600 \"$secrets\""
    fi
}

# account_can <path> <yes|no: close_folder will let the account in>: tests with the rights of the service account, or of nobody while it does
# not exist yet.
account_can() {
    local path="$1" user
    if user=$(id -u "$ACCOUNT" 2> /dev/null) && [ "$user" -ne 65534 ]; then
        setpriv --reuid="$user" --regid="$(id -g "$ACCOUNT")" --init-groups test -x "$path"
        return
    fi
    if [ "$2" == yes ]; then
        # Only root can look into the folder until then. What is below has to be open for everybody, and so has what is above.
        path=$(realpath "$path")
        while [[ "$path" == "$CONFIG_DIR"/* ]]; do
            [ -n "$(find "$path" -maxdepth 0 -perm -001)" ] || return 1
            path=$(dirname "$path")
        done
        [ "$path" != "$CONFIG_DIR" ] || path=$(dirname "$path")
    fi
    setpriv --reuid=65534 --regid=65534 --clear-groups test -x "$path"
}

# The real folder with the program of a service.conf. For "python3 server.py" and "/opt/jdk/bin/java -jar app.jar", that is the folder where it
# starts.
program_folder() {
    local folder
    folder=$(realpath "$(dirname "$PROGRAM")")
    [[ "$PROGRAM" == "$CONFIG_DIR"/* || "$folder/" == "$CONFIG_DIR"/* ]] || folder=$(realpath "$WORKING_FOLDER")
    echo "$folder"
}

# open_for_all <path>: yes or no, asked with the rights of a number that no account has. Not with those of nobody, because a service can run
# as nobody. Prints nothing when it could not ask.
open_for_all() {
    setpriv --reuid=65533 --regid=65533 --clear-groups sh -c 'if test -x "$1"; then echo yes; else echo no; fi' sh "$1" 2> /dev/null || true
}

# others_in_folder <real folder> <account of the service>: the files that let another account read something in there. Closing the folder would
# take it away.
others_in_folder() {
    local file path pattern account unit last="" marks='[:space:];:,"'"'"'(){}<>'
    local -A links=()
    # Every path in these files, up to a mark. Only the path of the folder itself is also found with spaces and marks in it.
    # shellcheck disable=SC2001 # the built-in replacement cannot put a backslash in front of what it found
    pattern="$(sed 's/[][\.*^$+?(){}|]/\\&/g' <<< "$1")([/$marks]|\$)|/[^$marks]+"
    while IFS= read -r -d '' file && IFS= read -r path; do
        [ "$file" != "$last" ] || continue
        # Goes up from the path until it is the folder. A link such as /var/www/my-app can lead there too.
        path="${path%[!/[:alnum:]]}"
        until [ -z "$path" ] || [ "$path" -ef "$1" ]; do
            if [ -L "$path" ]; then
                [ -n "${links[$path]:-}" ] || links[$path]=$(readlink -f "$path" || echo none)
                [[ "${links[$path]}" != "$1"/* ]] || break
            fi
            path="${path%/*}"
        done
        [ -n "$path" ] || continue
        last="$file"
        if [[ "$file" == */systemd/system/* ]]; then
            # my-app.service, also for my-app.service.d/more.conf, and any instance of my-app@.service
            unit="${file#*/systemd/system/}"
            unit="${unit%%/*}"
            unit="${unit%.d}"
            unit="${unit/@./@x.}"
            [ "$unit" != "$NAME.service" ] || continue
            # root can read everything. A service without User= runs as root. With DynamicUser=yes, systemd fills it in.
            case "$(unit_property "$unit" User 2> /dev/null || true)" in "" | root | 0 | "$2") continue ;; esac
        fi
        echo "$file"
    done < <(grep -rIsoZE -- "$pattern" "$UNIT_DIR" /usr/lib/systemd/system /etc/nginx /etc/apache2 /etc/httpd /etc/caddy || true)
    # Another service in the same folder, also when it is not installed yet. In a shell of its own, because this reads its settings.
    for file in "$1"/*.conf; do
        account=$( (read_config "$file" && [ "${CONF[TYPE]:-}" == program ] && echo "${CONF[ACCOUNT]:-${CONF[NAME]:-}}") 2> /dev/null) || continue
        case "$account" in "" | root | "$2") ;; *) echo "$file" ;; esac
    done
}

# foreign_group <folder> <account>: the group that can open the folder, when it is neither the one of root nor the one of this service, also of the
# account with which it is installed now
foreign_group() {
    local group account
    group=$(getent group "$(stat -Lc %g "$1")" | cut -d: -f1) || return 0
    for account in root "$2" "$(unit_property "$NAME.service" User)"; do
        [ "$group" != "$(id -gn "$account" 2> /dev/null)" ] || return 0
    done
    echo "$group"
}

# why_open <real folder with the program> <folder of the application> <account> [ACCOUNT of service.conf]: why the installer does not close the
# folder of the application, and what a person can do. Prints nothing when it can be closed.
why_open() {
    local folder own before found
    folder=$(realpath "$2")
    if [[ "$1/" != "$folder"/* ]]; then
        printf '%s\n' "The program is not in $2, so closing that folder would not help." "Move the program to a folder in there"
        return 0
    fi
    if [ "$(basename "$folder")" != "$NAME" ]; then
        printf '%s\n' "$2 is not named $NAME, so it can hold more than this application." \
            "Give $NAME a folder of its own, such as /opt/$NAME: move service.conf and the program there, and install it from there"
        return 0
    fi
    # Not what belongs to a number without an account: nobody works with that. No account has the number 65533.
    own=$(id -u "$3" 2> /dev/null || echo 65533)
    before=$(id -u "$(unit_property "$NAME.service" User)" 2> /dev/null || echo 65533) # another one, when ACCOUNT has changed
    found=$(find "$folder" \( -uid "$own" -o -uid "$before" \) -prune -o ! -uid 0 ! -nouser -print -quit)
    if [ -n "$found" ]; then
        printf '%s\n' "$found belongs to $(stat -c %U "$found"), who works in this folder too." \
            "When that is no longer needed, run: sudo chown root \"$found\"    (with -R for a folder of your program)"
        return 0
    fi
    found=$(foreign_group "$folder" "$3")
    if [ -n "$found" ]; then
        printf '%s\n' "The group $found can open $2, and closing it for the service would take that away." \
            "When the group no longer needs it, run: sudo chgrp root \"$2\""
        return 0
    fi
    found=$(others_in_folder "$folder" "$3")
    if [ -n "$found" ]; then
        printf '%s\n' "Other accounts read files in $2, because of:" "$found" "Move what they need to a place of its own"
    elif [ -n "${4:-}" ]; then
        printf '%s\n' "service.conf names ACCOUNT=$4, and only you know what else uses this account." "When nothing else needs $2, run: $(close_command "$2" "$4")"
    fi
}

# close_command <folder> <account>
close_command() { echo "sudo chgrp $(id -gn "$2") \"$1\" && sudo chmod 750 \"$1\""; }

# An account that was there before belongs to something else, such as the user backup of Debian.
is_own_account() {
    [ "$(getent passwd "$1" | cut -d: -f5)" == "$ACCOUNT_COMMENT" ] || { is_installed && grep -qx "User=$1" "$UNIT_DIR/$NAME.service"; }
}

# refuse_closed <path> <yes|no, as for account_can>: the account cannot open the path. Finds the folder on the way that is closed, and says what helps
# without opening it for everybody.
refuse_closed() {
    local folder closed="$1" group more="" hints=()
    folder=$(realpath "$1")
    while [ "$folder" != / ]; do
        account_can "$folder" "$2" || closed="$folder"
        folder=$(dirname "$folder")
    done
    if [[ "$closed" == "$CONFIG_DIR"/* ]] && { [ "$2" == yes ] || [ "$(open_for_all "$CONFIG_DIR")" == no ]; }; then
        # In a folder that is closed for others, this opens nothing for them.
        hints=("Run: sudo chmod o+rx \"$closed\"")
    elif [[ "$closed" == "$CONFIG_DIR"/* ]] && id "$ACCOUNT" > /dev/null 2>&1; then
        # Others can look into the folder, but not into this part of it, and that stays so.
        [ ! -d "$closed" ] || more="-R "
        hints=("Run: sudo chgrp $more$(id -gn "$ACCOUNT") \"$closed\" && sudo chmod ${more}g+rX \"$closed\"")
        group=$(foreign_group "$closed" "$ACCOUNT")
        [ -z "$group" ] || hints+=("The group $group cannot open it any more then")
    else
        if [[ "$closed/" == "$CONFIG_DIR"/* ]]; then
            mapfile -t hints < <(why_open "$CONFIG_DIR" "$CONFIG_DIR" "$ACCOUNT" "${CONF[ACCOUNT]:-}")
            if [ "${#hints[@]}" -eq 0 ] && id "$ACCOUNT" > /dev/null 2>&1; then
                hints=("Run: $(close_command "$CONFIG_DIR" "$ACCOUNT")")
            elif [ "${#hints[@]}" -eq 0 ]; then
                hints=("Its account was deleted. Run: sudo $TOOLKIT_COMMAND uninstall $NAME, and then install it again. The data stays")
            fi
        else
            hints=("Put what $NAME needs into a folder that it can open, such as /opt/$NAME")
        fi
        group=$(foreign_group "$closed" "$ACCOUNT")
        [ -z "$group" ] || ! id "$group" > /dev/null 2>&1 ||
            hints+=("or let it run with the account that can open this one: ACCOUNT=$group in $CONFIG_FILE")
    fi
    fail "The account $ACCOUNT cannot open $1. $closed belongs to $(stat -c %U "$closed") and the group $(stat -c %G "$closed"), with the rights $(stat -c %a "$closed")." "${hints[@]}"
}

check_program() {
    local path closes=no
    if [ -z "${CONF[ACCOUNT]:-}" ]; then
        ! id "$ACCOUNT" > /dev/null 2>&1 || is_own_account "$ACCOUNT" ||
            fail "An account named $ACCOUNT already exists, and this toolkit did not create it." \
                "Choose another NAME, or write ACCOUNT=$ACCOUNT if the service is meant to run as this account."
    else
        id "$ACCOUNT" > /dev/null 2>&1 || fail "ACCOUNT $ACCOUNT does not exist." \
            "Create it first, or leave ACCOUNT out: the installer then creates the system account $NAME."
    fi
    is_installed || [ -n "$(why_open "$(program_folder)" "$CONFIG_DIR" "$ACCOUNT" "${CONF[ACCOUNT]:-}")" ] || closes=yes
    for path in "$CONFIG_DIR" "$WORKING_FOLDER" "$PROGRAM"; do
        account_can "$path" "$closes" || refuse_closed "$path" "$closes"
    done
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
