#!/usr/bin/env bash
# Starts an image the strict way, as this toolkit and a careful Kubernetes cluster do, and says what is missing for
# production: a user other than root, a read-only file system, no special rights, an answer, a clean stop.
#
#   ./docker/check.sh IMAGE [options]            for example: ./docker/check.sh ghcr.io/me/my-app:1.2.3
#
#   --port 8080            the port in the container. Not given: the one the image names (EXPOSE), otherwise 8080
#   --health /health       the address that answers when the application works. "none" for one that answers no requests
#   --data /data           the folder for what must survive an update. Not given: /data, when the image has it
#   --env NAME=value       a variable the application needs, as often as you like. NAME alone takes the value from your
#                          shell, which is the way for a password
#   --network NAME         a Docker network, for an application that needs its database to start
#   --user 1000            start as this user, as DOCKER_OPTION=--user=1000 does
#   --tmpfs /run:mode=1777 one more folder that may be written and is lost at every stop, as often as you like. The mode lets
#                          every user write to it, without it only the owner of the folder in the image
#   --timeout 60           seconds the application may take to answer
#
# It works with every Linux image. It runs in containers with names of their own, which are removed at the end.
#
# Exit codes: 0 = nothing to fix, 1 = something to fix, 2 = it could not be checked.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /data alone

fail() {
    echo "ERROR: $1" >&2
    shift
    [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
    exit 2
}

FIXES=0 LOOKS=0
ok() { echo "  ok   $1"; }
advice() { [ "$#" -eq 0 ] || printf '       %s\n' "$@"; }
fix() { FIXES=$((FIXES + 1)); echo "  FIX  $1"; shift; advice "$@"; }
look() { LOOKS=$((LOOKS + 1)); echo "  LOOK $1"; shift; advice "$@"; }

# ---------------------------------------------------------------------------------------------------------------------
# Containers
# ---------------------------------------------------------------------------------------------------------------------

PREFIX=image-check-$$-$RANDOM
CONTAINERS=()
STARTS=()

# Only what this script has created, by name. Each container has a volume with the same name.
# shellcheck disable=SC2329 # the trap below calls it
cleanup() {
    local status=$?
    trap '' INT TERM HUP
    # A container that is just being created would come after the removal, and stay.
    [ "${#STARTS[@]}" -eq 0 ] || wait "${STARTS[@]}" 2> /dev/null || true
    if [ "${#CONTAINERS[@]}" -gt 0 ]; then
        # In a process group of its own, as in begin(): docker listens to a second Ctrl+C, although it is ignored here.
        set -m
        {
            docker rm -fv "${CONTAINERS[@]}" || true
            docker volume rm -f "${CONTAINERS[@]}" || true
        } > /dev/null 2>&1 < /dev/null &
        set +m
        wait "$!" || true
    fi
    [ -z "${WORK:-}" ] || rm -rf "$WORK"
    exit "$status"
}

inspect_image() { docker image inspect -f "$1" "$IMAGE"; }
inspect_container() { docker container inspect -f "$2" "$1" 2> /dev/null; }

# begin <container> <docker option>...    without waiting. An error of Docker itself, such as a missing program, goes to a file
# In a process group of its own ("set -m"): Ctrl+C would end only the command, while Docker goes on and creates the container.
begin() {
    local name=$1
    shift
    [ "$HAS_DATA" == no ] || set -- "$@" -v "$name:$DATA"
    [ "$HEALTH" == none ] || set -- "$@" -p "127.0.0.1::$PORT"
    set -m
    docker run -d --name "$name" "${OPTIONS[@]}" "$@" "$IMAGE" > /dev/null 2> "$WORK/$name" < /dev/null &
    STARTS+=("$!")
    set +m
}

start() { # <container> <docker option>...
    begin "$@"
    wait "${STARTS[-1]}" || true
}

# Prints how a start ended: the HTTP status and the seconds it took, "running", "silent", or "ended" and the exit code.
wait_for() { # <container> <seconds>
    local begin=$SECONDS address state code last=silent
    while [ "$((SECONDS - begin))" -le "$2" ]; do
        state=$(inspect_container "$1" '{{.State.Status}}') || state=gone
        if [ "$state" != running ]; then
            echo "ended $(inspect_container "$1" '{{.State.ExitCode}}' || echo unknown)"
            return
        fi
        if [ "$HEALTH" == none ]; then
            # Without an address to ask, eight seconds without a crash have to be enough.
            [ "$((SECONDS - begin))" -lt 8 ] || { echo running; return; }
        else
            address=$(docker port "$1" "$PORT/tcp" 2> /dev/null | head -n 1) || address=""
            code=$(curl --noproxy '*' --silent --max-time 5 --output /dev/null --write-out '%{http_code}' "http://$address$HEALTH") || true
            # Many applications answer 503 until they are ready. Every other status is final.
            case "$code" in
                000 | '') ;;
                5??) last="$code $((SECONDS - begin))" ;;
                *) echo "$code $((SECONDS - begin))"; return ;;
            esac
        fi
        sleep 0.5
    done
    echo "$last"
}

works() { [[ "$1" == running || "$1" =~ ^[0-9]{3}\  ]]; }

show_log() { # <container>
    local lines
    lines=$({ docker logs --tail 8 "$1" 2>&1; cat "$WORK/$1"; } | tr -d '\r' | grep -v '^[[:space:]]*$' | cut -c 1-200 | tail -n 8) || true
    [ -z "$lines" ] || { echo "       Its last log lines:"; printf '       | %s\n' "${lines//$'\n'/$'\n'       | }"; }
}

# ---------------------------------------------------------------------------------------------------------------------
# What the image says about itself
# ---------------------------------------------------------------------------------------------------------------------

check_tag() {
    local tag=${IMAGE##*/}
    if [[ "$IMAGE" == *@sha256:* ]]; then
        ok "The digest fixes the exact image"
        return
    fi
    if [[ "$IMAGE" =~ ^(sha256:)?[0-9a-f]+$ && "$(inspect_image '{{.Id}}')" == "sha256:${IMAGE#sha256:}"* ]]; then
        fix "$IMAGE is the id of an image on this computer, and names no version" \
            "Give it a name and a version: docker tag $IMAGE ghcr.io/me/my-app:1.2.3"
        return
    fi
    if [[ "$tag" == *:* ]]; then tag=${tag##*:}; else tag=""; fi
    if [[ "$tag" == *[0-9]* ]]; then
        ok "The tag $tag names a version"
    else
        fix "The tag '${tag:-latest}' does not name a version: nobody can tell what runs, and there is no way back" \
            "Give every version a tag of its own: docker build -t ghcr.io/me/my-app:1.2.3 ."
    fi
}

check_size() {
    local size
    size=$(($(inspect_image '{{.Size}}') / 1000000))
    if [ "$size" -le 1000 ]; then
        ok "The image has $size MB"
    else
        look "The image has $size MB, which every server has to download" \
            "Often the compiler and the source code are still in it. A second FROM leaves them behind, see docker/*/Dockerfile"
    fi
}

# Prints the number of a user from the /etc/passwd of the image.
number_of() { docker cp -L "$PREFIX-image:/etc/passwd" - 2> /dev/null | tar -xO 2> /dev/null | awk -F: -v user="$1" '$1 == user { print $3; exit }'; }

# Sets USER_ID, the number of the user, or leaves it empty.
check_user() {
    local name=${USER_OPTION:-$(inspect_image '{{.Config.User}}')} from="The image starts"
    name=${name%%:*}
    [ -z "$USER_OPTION" ] || from="With --user, it starts"
    if [[ "$name" =~ ^[0-9]+$ ]]; then USER_ID=$((10#$name)); else USER_ID=$(number_of "${name:-root}") || true; fi
    if [ -z "$name" ] || [ "$name" == root ] || [ "$USER_ID" == 0 ]; then
        USER_ID=0
        fix "$from as root" \
            "Your own image: add a user in the Dockerfile, and USER 10001 before ENTRYPOINT, see docker/*/Dockerfile" \
            "Somebody else's image: look for a variant without root, or try a user of its own. Many have one:" \
            "  docker run --rm --entrypoint cat $IMAGE /etc/passwd" \
            "  $0 $IMAGE --user NUMBER" \
            "When that works: DOCKER_OPTION=--user=NUMBER in service.conf, podSecurityContext.runAsUser in the chart"
    elif [[ "$name" =~ ^[0-9]+$ ]]; then
        ok "$from as the user $USER_ID, not as root"
    else
        fix "$from as the user '$name', by name. Kubernetes cannot tell that this is not root, and refuses it" \
            "Your own image: USER ${USER_ID:-10001} in the Dockerfile" \
            "Somebody else's image: podSecurityContext.runAsUser: ${USER_ID:-NUMBER} in the values of the chart. A server with Docker needs nothing"
    fi
}

# Prints the numbers of the groups that the application is in: the one that was named with the user, otherwise those in
# /etc/passwd and /etc/group of the image. A number that is in neither gets the group 0.
groups_of_user() {
    local user=${USER_OPTION:-$(inspect_image '{{.Config.User}}')}
    { docker cp -L "$PREFIX-image:/etc/passwd" - | tar -xO; echo "=="; docker cp -L "$PREFIX-image:/etc/group" - | tar -xO; } 2> /dev/null |
        awk -F: -v id="${USER_ID:-none}" -v group="${user#"${user%%:*}"}" '
            BEGIN { sub(/^:/, "", group); main = 0 }
            /^==$/ { groups = 1; next }
            !groups && $3 == id && name == "" { name = $1; main = $4 }
            groups && group != "" && $1 == group { group = $3 }
            groups && group == "" && name != "" && index("," $4 ",", "," name ",") { print $3 }
            END { print group == "" ? main : group }' || true
}

# Names only. A value never appears here, and neither does it in an error.
secret_names() {
    awk '{ at = index($0, "="); if (at > 1 && at < length($0)) print substr($0, 1, at - 1) }' |
        grep -iE '(PASSWORD|PASSWD|_PWD$|SECRET|TOKEN|API_?KEY|PRIVATE_?KEY|ACCESS_?KEY|CREDENTIAL|CONNECTION_?STRING)' |
        grep -ivE '_(FILE|PATH|DIR)$' | sort -u | paste -sd ' ' - || true
}

check_secrets() {
    local variables arguments
    variables=$(inspect_image '{{range .Config.Env}}{{println .}}{{end}}' | secret_names)
    # A build argument stays in the history, as "ARG NPM_TOKEN=abc", and with every RUN after it. There the number says how many
    # come before the command: "RUN |1 NPM_TOKEN=abc npm ci". The old builder writes "/bin/sh -c #(nop)" before ARG.
    arguments=$(docker history --no-trunc --format '{{.CreatedBy}}' "$IMAGE" | sed -E 's/^(RUN|\/bin\/sh -c #\(nop\)) +//' | awk '
        /^ARG / { count = NF; first = 2 }
        /^\|[0-9]+ / { count = substr($1, 2) + 0; first = 2 }
        !/^(ARG |\|[0-9]+ )/ { next }
        { for (i = first; i <= NF && count > 0; i++) if ($i ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { gsub(/["\047]/, "", $i); print $i; count-- } }' | secret_names)
    if [ -z "$variables$arguments" ]; then
        ok "No variable or build argument in the image looks like a secret"
        return
    fi
    [ -z "$variables" ] || fix "Variables in the image look like secrets: $variables" \
        "Everybody who can download the image can read them. Remove ENV from the Dockerfile, and give the value at the start:" \
        "ENV_FILE in service.conf, envFromSecrets in the chart. If the value is real, change it: it is no secret any more"
    [ -z "$arguments" ] || fix "Build arguments that look like secrets are in the history of the image: $arguments" \
        "Use RUN --mount=type=secret instead of ARG, see docker/*/Dockerfile. If the value is real, change it"
}

check_volumes() {
    local path
    while read -r path; do
        [ -n "$path" ] && [ "$path" != "$DATA" ] || continue
        look "The image wants to keep data in $path" \
            "Without a name, this data stays behind at every update. Server: VOLUME=my-app-data:$path in service.conf" \
            "Kubernetes: persistence.mountPath: $path. Check it with: --data $path"
    done < <(inspect_image '{{range $path, $_ := .Config.Volumes}}{{println $path}}{{end}}')
}

# ---------------------------------------------------------------------------------------------------------------------
# How it starts
# ---------------------------------------------------------------------------------------------------------------------

READ_ONLY=(--read-only)
CAPABILITIES=(--cap-drop ALL)
PRIVILEGES=(--security-opt no-new-privileges)

# Sets RUNNING to a container that works, or leaves it empty.
check_start() {
    local result
    RUNNING=$PREFIX-strict
    start "$RUNNING" "${READ_ONLY[@]}" "${CAPABILITIES[@]}" "${PRIVILEGES[@]}"
    result=$(wait_for "$RUNNING" "$TIMEOUT")
    if works "$result"; then
        ok "It starts with a read-only file system and without special rights"
        check_answer "$result"
        return
    fi
    find_reason "$result"
}

check_answer() { # <result of wait_for>
    local code=${1%% *}
    case "$code" in
        running) ok "It keeps running" ;;
        2??) ok "It answers http://...:$PORT$HEALTH with $code after ${1#* } s" ;;
        3??) look "$HEALTH answers $code, which leads somewhere else" \
            "A redirect also comes when the application is broken. Name an address that answers 200: --health /..." ;;
        404) fix "$HEALTH does not exist (404), so nobody can ask whether the application works" \
            "Name the right address: --health /... Or add one to the application that answers 200 when it can take requests" ;;
        401 | 403) fix "$HEALTH answers $code, so nobody can ask without signing in whether the application works" \
            "Let this one address answer without a password, and tell nothing but that it works. Or name another: --health /..." ;;
        *) fix "$HEALTH answers $code: the application runs and does not work"
            show_log "$RUNNING" ;;
    esac
    if [ "$HEALTH" != none ] && [ "$PORT" -lt 1024 ]; then
        look "It listens on port $PORT. Some Kubernetes clusters allow ports below 1024 only for root" \
            "Better 8080, when the application lets you choose. The address for the users does not change"
    fi
}

# It did not come up. Is it the application, or one of the settings? The same image again, without them.
find_reason() { # <result of wait_for>
    local without=$PREFIX-without result=$1 trial limit begin=$SECONDS how
    case "$1" in
        silent) how="It runs, but nothing answers on port $PORT" ;;
        ended*) how="It ended with exit code ${1#* }" ;;
    esac
    start "$without"
    result=$(wait_for "$without" "$TIMEOUT")
    if ! works "$result"; then
        if [ "$result" == silent ]; then
            fix "Nothing answers on port $PORT within $TIMEOUT s, also without the strict settings" \
                "Is it another port? The image names: $(exposed_ports)" "Then: --port NUMBER" \
                "Does the application listen on localhost only? In a container it has to be 0.0.0.0" \
                "Does it need longer? --timeout 180. Does it answer no requests at all? --health none"
        else
            fix "It does not start, also without the strict settings: it ended with exit code ${result#* }" \
                "Often a variable or the database is missing: --env NAME=value, --network NAME"
        fi
        show_log "$without"
        RUNNING=""
        return
    fi
    # Enough for a slow start, and no minute of waiting for each one that hangs.
    limit=$(((SECONDS - begin) * 3 + 10))
    [ "$limit" -le "$TIMEOUT" ] || limit=$TIMEOUT
    docker stop -t 2 "$without" > /dev/null 2>&1 || true

    for trial in read-only capabilities privileges both; do CONTAINERS+=("$PREFIX-$trial"); done
    begin "$PREFIX-read-only" "${CAPABILITIES[@]}" "${PRIVILEGES[@]}"
    begin "$PREFIX-capabilities" "${READ_ONLY[@]}" "${PRIVILEGES[@]}"
    begin "$PREFIX-privileges" "${READ_ONLY[@]}" "${CAPABILITIES[@]}"
    begin "$PREFIX-both" "${PRIVILEGES[@]}"
    wait
    for trial in read-only capabilities privileges both; do
        wait_for "$PREFIX-$trial" "$limit" > "$WORK/result-$trial" &
    done
    wait

    RUNNING=$without
    for trial in read-only capabilities privileges both; do
        works "$(cat "$WORK/result-$trial")" && [ "$(inspect_container "$PREFIX-$trial" '{{.State.Running}}')" == true ] || continue
        RUNNING=$PREFIX-$trial
        break
    done
    case "$RUNNING" in
        *-read-only) blame_read_only "$how" ;;
        *-capabilities) blame_capabilities "$how, because it has no special rights (--cap-drop=ALL)" ;;
        *-privileges)
            fix "$how, because of --security-opt=no-new-privileges" \
                "A program in it gets more rights with sudo or a setuid file. Start it as the user it needs from the beginning: --user" ;;
        *-both)
            blame_read_only "$how"
            blame_capabilities "It also needs special rights of root, which --cap-drop=ALL takes away" ;;
        *)
            fix "$how. It works only without all of --read-only, --cap-drop=ALL and no-new-privileges" \
                "Take a variant of the image that is made to run without root"
            docker start "$without" > /dev/null
            wait_for "$without" "$limit" > "$WORK/result-without" ;;
    esac
    [ "${#TRY[@]}" -eq 0 ] || advice "Try it:" "  $0 $IMAGE${ARGUMENTS:+ $ARGUMENTS} ${TRY[*]}"
    show_log "$PREFIX-strict"
    echo "       What follows was checked without the settings that are in the way."
    [ "$RUNNING" == "$without" ] || result=$(cat "$WORK/result-${RUNNING#"$PREFIX-"}")
    check_answer "$result"
}

exposed_ports() {
    local ports
    ports=$(inspect_image '{{range $port, $_ := .Config.ExposedPorts}}{{$port}} {{end}}')
    ports=${ports% }
    echo "${ports:-none}"
}

# The folders that the application has changed where it was allowed to: what "docker diff" lists, without the folders that are
# only there because something in them has changed.
written_folders() { # <container>
    docker diff "$1" | cut -c 3- | sort | awk -v data="$DATA" '
        { path[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++) {
                if (i < NR && index(path[i + 1], path[i] "/") == 1) continue
                folder = path[i]; sub("/[^/]*$", "", folder)
                if (folder == "" || (folder "/") ~ "^/(tmp|dev|proc|sys)/" || folder == data) continue
                print folder
            }
        }' | sort -u | awk '{ for (f in seen) if (index($0, f "/") == 1) next; seen[$0]; print }'
}

# Folders for what may be lost, by their purpose or because the image has nothing there.
is_disposable() { # <folder>
    local entries
    case "$1" in /run | /run/* | /var/run | /var/run/* | /var/cache/* | /var/tmp | /var/lock) return 0 ;; esac
    entries=$(docker cp "$PREFIX-image:$1" - 2> /dev/null | tar -t 2> /dev/null | head -n 2 | wc -l) || true
    [ "$entries" -le 1 ]
}

blame_read_only() { # <what happened>
    local folder count=0 empty=() full=()
    while read -r folder; do
        count=$((count + 1))
        [ "$count" -le 8 ] || break
        if is_disposable "$folder"; then empty+=("$folder"); else full+=("$folder"); fi
    done < <(written_folders "$RUNNING")
    fix "$1, because its file system is read-only"
    if [ "$count" -eq 0 ]; then
        advice "It wants to write somewhere. The log below says where" \
            "Allow a folder: DOCKER_OPTION=--tmpfs=/folder:mode=1777 in service.conf, writablePaths in the chart. Try it with:" \
            "  --tmpfs /folder:mode=1777"
    fi
    if [ "${#empty[@]}" -gt 0 ]; then
        advice "It writes to ${empty[*]}. When that may be lost at every stop, allow it:" \
            "  service.conf:$(printf ' DOCKER_OPTION=--tmpfs=%s:mode=1777' "${empty[@]}")" \
            "  chart:        writablePaths: [/tmp$(printf ', %s' "${empty[@]}")]" \
            "When it must stay: VOLUME in service.conf, persistence.mountPath in the chart"
        for folder in "${empty[@]}"; do TRY+=(--tmpfs "$folder:mode=1777"); done
    fi
    if [ "${#full[@]}" -gt 0 ]; then
        advice "It also writes to ${full[*]}, where the image has files of its own. An empty folder in this place would hide them" \
            "Some applications only try this and go on without. Otherwise, one of these:" \
            "  A setting of the application, so that it writes to /tmp, or to ${DATA:-/data} when it must stay" \
            "  A volume in this place. Docker fills a new one with the files of the image, Kubernetes does not:" \
            "  $0 $IMAGE${ARGUMENTS:+ $ARGUMENTS} --data ${full[0]}"
    fi
}

blame_capabilities() { # <what happened>
    local name=$PREFIX-three options=("${PRIVILEGES[@]}" "${CAPABILITIES[@]}" --cap-add CHOWN --cap-add SETGID --cap-add SETUID) ids=""
    [[ "$RUNNING" == *-both ]] || options+=("${READ_ONLY[@]}")
    CONTAINERS+=("$name")
    start "$name" "${options[@]}"
    fix "$1"
    if works "$(wait_for "$name" 20)"; then
        # Which user do its processes end up with?
        ids=$(docker top "$name" -eo uid,pid 2> /dev/null | awk 'NR > 1 && $1 != 0 { print $1 }' | sort -un | paste -sd ' ' -) || true
        advice "It starts as root and changes its user itself${ids:+, to ${ids%% *}}. Best is to start as that user from the beginning:" \
            "DOCKER_OPTION=--user=${ids%% *} in service.conf, podSecurityContext.runAsUser: ${ids%% *} in the chart" \
            "If that does not work, give back these three in service.conf. A strict Kubernetes cluster refuses that:" \
            "  DOCKER_OPTION=--cap-add=CHOWN  DOCKER_OPTION=--cap-add=SETGID  DOCKER_OPTION=--cap-add=SETUID"
    else
        advice "It needs one of the rights of root. Look for a variant of the image that is made to run without root"
    fi
    [ -z "${ids%% *}" ] || TRY+=(--user "${ids%% *}")
    docker stop -t 2 "$name" > /dev/null 2>&1 || true
}

# ---------------------------------------------------------------------------------------------------------------------
# While it runs, and when it stops
# ---------------------------------------------------------------------------------------------------------------------

check_healthcheck() {
    local status end=$((SECONDS + 20)) shown
    if [ "$HAS_HEALTHCHECK" == no ]; then
        fix "The image has no HEALTHCHECK, so Docker only knows that it runs, not that it works" \
            "Your own image: HEALTHCHECK in the Dockerfile, see docker/*/Dockerfile. It also works without curl" \
            "Somebody else's image: HEALTH_URL=http://127.0.0.1:.../... in service.conf. Kubernetes only uses its own probes"
        return
    fi
    status=$(inspect_container "$RUNNING" '{{.State.Health.Status}}') || status=unknown
    while [ "$status" != healthy ] && [ "$SECONDS" -lt "$end" ]; do
        sleep 0.5
        status=$(inspect_container "$RUNNING" '{{.State.Health.Status}}') || status=unknown
    done
    if [ "$status" == healthy ]; then
        ok "Its HEALTHCHECK says healthy"
    else
        shown=$(inspect_container "$RUNNING" '{{range .State.Health.Log}}{{println .ExitCode .Output}}{{end}}' | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c 1-200) || true
        fix "Its HEALTHCHECK says $status, although it runs" "The last result: ${shown:-none}" \
            "Often the program in it, such as curl, is not in the image, or port and address are others"
    fi
}

check_data() {
    local entry owner group
    [ "$HAS_DATA" == yes ] || return 0
    # "drwxr-xr-x 10001/10001 ..." with GNU tar, "drwxr-xr-x 0 10001 10001 ..." on macOS
    entry=$(docker cp "$RUNNING:$DATA/." - 2> /dev/null | tar --numeric-owner -tvf - 2> /dev/null | head -n 1) || true
    owner=$(awk '{ if (split($2, id, "/") == 2) print id[1]; else print $3 }' <<< "$entry")
    group=$(awk '{ if (split($2, id, "/") == 2) print id[2]; else print $4 }' <<< "$entry")
    if [ "$owner" == "$USER_ID" ] || [ "${entry:8:1}" == w ] || { [ "${entry:5:1}" == w ] && grep -Fqx -- "${group:-none}" <<< "$(groups_of_user)"; }; then
        ok "It may write to $DATA"
    elif [ "$USER_ID" == 0 ]; then
        # Root may write everywhere because of a capability, which is gone.
        fix "$DATA belongs to the user ${owner:-?}. Root without special rights cannot write there" \
            "Start it as that user: DOCKER_OPTION=--user=$owner, podSecurityContext.runAsUser: $owner in the chart. Try it:" \
            "  $0 $IMAGE${ARGUMENTS:+ $ARGUMENTS} --user $owner"
    else
        fix "$DATA belongs to the user ${owner:-?}, and the application runs as ${USER_ID:-another one}: it cannot write there" \
            "Your own image, before USER: RUN install -d -o ${USER_ID:-10001} -g ${USER_ID:-10001} $DATA" \
            "Somebody else's image: give the volume to the user once:" \
            "  docker run --rm --user 0 -v my-app-data:/data busybox:1.38.0 chown -R ${USER_ID:-NUMBER} /data" \
            "In Kubernetes, podSecurityContext.fsGroup of the chart does it"
    fi
}

check_log() {
    local lines
    # Without "head": it would end docker early, which counts as an error.
    lines=$(docker logs "$RUNNING" 2>&1 | wc -c) || lines=0
    if [ "$lines" -gt 0 ]; then
        ok "Its log goes to the output of the container"
    else
        look "It has written nothing to its output" \
            "Does it write its log to a file? That is lost at every stop. Let it write to stdout: the journal or Kubernetes keeps it"
    fi
}

# In tenths of a second. Bash 4 cannot tell, but the "date" of Linux can, and macOS has Bash 5 from Homebrew.
now() {
    local time=${EPOCHREALTIME:-$(date +%s.%N)}
    time=${time/[.,]/}
    echo "${time:0:11}"
}

stop_seconds() { # <container>    prints the time it took in tenths of a second
    local begin
    begin=$(now)
    docker stop -t 10 "$1" > /dev/null
    echo $(($(now) - begin))
}

check_stop() {
    local signal code time name=$PREFIX-init entrypoint hints=()
    if [ "$(inspect_container "$RUNNING" '{{.State.Running}}')" != true ]; then
        fix "It ended by itself after a few seconds, with exit code $(inspect_container "$RUNNING" '{{.State.ExitCode}}')"
        show_log "$RUNNING"
        return
    fi
    signal=$(inspect_image '{{.Config.StopSignal}}')
    signal=${signal:-SIGTERM}
    time=$(stop_seconds "$RUNNING")
    code=$(inspect_container "$RUNNING" '{{.State.ExitCode}}')
    if [ "$code" -eq 137 ] && [ "$time" -ge 95 ]; then
        entrypoint=$(inspect_image '{{range .Config.Entrypoint}}{{.}} {{end}}{{range .Config.Cmd}}{{.}} {{end}}')
        if [[ "$entrypoint" =~ ^/bin/(ba)?sh\ -c\  ]]; then
            hints+=("The image starts a shell, which does not pass the signal on. In the Dockerfile, write brackets:"
                "  ENTRYPOINT [\"my-app\", \"--option\"]   and not   ENTRYPOINT my-app --option")
        else
            hints+=("The first process of a container has to react to $signal itself. In a start script, call the application with"
                "\"exec\". In the application, end when the signal arrives. npm does not pass it on: start node itself")
        fi
        # Somebody else's image cannot be changed. Does a small first process that passes signals on help?
        CONTAINERS+=("$name")
        start "$name" --init "${STARTED_WITH[@]}"
        if works "$(wait_for "$name" 30)" && [ "$(stop_seconds "$name")" -lt 95 ]; then
            hints+=("Somebody else's image: DOCKER_OPTION=--init in service.conf helps. Kubernetes has no such option")
        fi
        fix "It does not end on $signal. Docker killed it after 10 s: open requests are cut off, and every update waits" "${hints[@]}"
        show_log "$RUNNING"
    elif [ "$code" -eq 0 ] || [ "$code" -eq 143 ]; then
        ok "It ends on $signal after $((time / 10)).$((time % 10)) s, with exit code $code"
    else
        look "It ends on $signal after $((time / 10)).$((time % 10)) s, but with exit code $code, which looks like a crash" \
            "Let the application end with 0 when it was asked to stop"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------

main() {
    [ "$((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))" -ge 404 ] || fail "This needs Bash 4.4 or later, and this is ${BASH_VERSION%%(*}." \
        "On macOS: brew install bash, and open a new terminal." \
        "On Linux: run it on a newer system, such as Ubuntu 18.04, Debian 10 or RHEL 8. A server needs only the image, not this script."
    IMAGE="" PORT="" HEALTH=/health DATA="" USER_OPTION="" USER_ID="" TIMEOUT=60 OPTIONS=() HAS_DATA=no HAS_HEALTHCHECK=no TRY=() ARGUMENTS=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            --port | --health | --data | --env | --network | --user | --tmpfs | --timeout)
                [ "$#" -ge 2 ] || fail "$1 needs a value." "See: $0 --help"
                case "$1" in
                    --port) PORT=$2 ;;
                    --health) HEALTH=$2 ;;
                    --data) DATA=$2 HAS_DATA=yes ;;
                    --user) USER_OPTION=$2 OPTIONS+=(--user "$2") ;;
                    --timeout) TIMEOUT=$2 ;;
                    *) OPTIONS+=("$1" "$2") ;;
                esac
                # To repeat the command in an advice. The value of a variable stays out of it.
                ARGUMENTS+="${ARGUMENTS:+ }$1 $([ "$1" == --env ] && echo "${2%%=*}" || echo "$2")"
                shift ;;
            -*) fail "Unknown option $1." "See: $0 --help" ;;
            *)
                [ -z "$IMAGE" ] || fail "One image at a time: '$IMAGE' or '$1'?"
                IMAGE=$1 ;;
        esac
        shift
    done
    [ -n "$IMAGE" ] || fail "Which image?" "For example: $0 ghcr.io/me/my-app:1.2.3"
    [[ -z "$PORT" || "$PORT" =~ ^[0-9]{1,5}$ ]] || fail "--port is a number, not '$PORT'."
    [[ "$TIMEOUT" =~ ^[0-9]{1,4}$ ]] || fail "--timeout is a number of seconds, not '$TIMEOUT'."
    [[ "$HEALTH" == none || "$HEALTH" == /* ]] || fail "--health begins with a slash, such as /health, or is none."
    [[ -z "$DATA" || "$DATA" == /?* ]] || fail "--data is a folder in the container, such as /data."
    type -P docker > /dev/null || fail "Docker is not installed. See https://docs.docker.com/engine/install/"
    type -P curl > /dev/null || fail "curl is missing."
    docker version > /dev/null 2>&1 || fail "Docker does not answer. Is it running, and may this account use it?" "See: docker version"
    if ! docker image inspect "$IMAGE" > /dev/null 2>&1; then
        echo "Downloading $IMAGE"
        docker pull --quiet "$IMAGE" > /dev/null || fail "There is no image $IMAGE on this computer, and it cannot be downloaded."
    fi
    [ "$(inspect_image '{{.Os}}')" == linux ] || fail "$IMAGE is an image for Windows. This script checks Linux images."

    trap cleanup EXIT
    trap 'exit 2' INT TERM HUP
    WORK=$(mktemp -d)
    CONTAINERS+=("$PREFIX-image" "$PREFIX-strict" "$PREFIX-without")
    # Never started: it is there to look into the image, which may have no shell. An image without a command needs one named.
    docker create --name "$PREFIX-image" "$IMAGE" > /dev/null 2>&1 || docker create --name "$PREFIX-image" "$IMAGE" none > /dev/null ||
        fail "Docker cannot create a container from $IMAGE."
    if [ -z "$PORT" ]; then
        PORT=$(exposed_ports)
        [[ "$PORT" =~ ^([0-9]+)/tcp$ ]] && PORT=${BASH_REMATCH[1]} || PORT=8080
    fi
    if [ -z "$DATA" ]; then
        DATA=/data
        ! docker cp "$PREFIX-image:$DATA" - > /dev/null 2>&1 || HAS_DATA=yes
    fi
    OPTIONS+=(--tmpfs /tmp)
    case "$(inspect_image '{{if .Config.Healthcheck}}{{index .Config.Healthcheck.Test 0}}{{end}}')" in
        '' | NONE) ;;
        # The command of the image, but every second instead of every 30.
        *) HAS_HEALTHCHECK=yes OPTIONS+=(--health-interval 1s) ;;
    esac

    echo "$IMAGE"
    check_tag
    check_size
    check_user
    check_secrets
    check_volumes
    check_start
    if [ -n "$RUNNING" ]; then
        case "$RUNNING" in
            *-strict) STARTED_WITH=("${READ_ONLY[@]}" "${CAPABILITIES[@]}" "${PRIVILEGES[@]}") ;;
            *) STARTED_WITH=() ;;
        esac
        check_healthcheck
        check_data
        check_log
        check_stop
    fi
    echo
    if [ "$FIXES" -eq 0 ]; then
        echo "Nothing to fix$([ "$LOOKS" -eq 0 ] || echo ", $LOOKS to look at"). $IMAGE runs with the strict settings."
        exit 0
    fi
    echo "$FIXES to fix, $LOOKS to look at."
    exit 1
}

main "$@"
