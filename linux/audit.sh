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

FIXES=0 LOOKS=0
ok() { echo "  ok    $1"; }
fix() { # <what is wrong> <what to do>...
    FIXES=$((FIXES + 1))
    echo "  FIX   $1"
    shift
    printf '        %s\n' "$@"
}
look() {
    LOOKS=$((LOOKS + 1))
    echo "  LOOK  $1"
    shift
    [ "$#" -eq 0 ] || printf '        %s\n' "$@"
}
has() { type -P "$1" > /dev/null; }

# option <for TYPE=docker> <for compose.yaml>: the line that repairs a container, in the file where it belongs
option() {
    if [ "$TYPE" == docker ]; then echo "Add to service.conf: DOCKER_OPTION=$1"; else echo "Add to the service in $(basename "$COMPOSE_FILE"): $2"; fi
}

# ---------------------------------------------------------------------------------------------------------------------
# The service
# ---------------------------------------------------------------------------------------------------------------------

audit_state() {
    local restarts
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
    if ! systemctl is-active --quiet "$NAME.service"; then
        fix "It does not run" "Run: sudo $TOOLKIT_COMMAND logs $NAME"
        return
    fi
    ok "It runs"
    if systemctl is-enabled --quiet "$NAME.service"; then
        ok "It starts with the server"
    else
        fix "It does not start with the server" "Run: sudo systemctl enable $NAME"
    fi
    restarts=$(unit_property "$NAME.service" NRestarts)
    [ "$restarts" -eq 0 ] || look "It has crashed and was started again $restarts times" "The reason: sudo $TOOLKIT_COMMAND logs $NAME"
    if [ -z "${CONF[HEALTH_URL]:-}" ]; then
        fix "HEALTH_URL is not set, so an update that does not work is not noticed" \
            "Add an address that answers when the application works: HEALTH_URL=http://127.0.0.1:8080/health"
    elif answers "${CONF[HEALTH_URL]}"; then
        ok "${CONF[HEALTH_URL]} answers"
    else
        fix "${CONF[HEALTH_URL]} does not answer" "Run: sudo $TOOLKIT_COMMAND logs $NAME"
    fi
}

# audit_job <name> <what to call it>
audit_job() {
    if ! systemctl is-active --quiet "$1.timer"; then
        fix "$2 is not scheduled at the moment" "Run: sudo systemctl enable --now $1.timer"
    elif [ "$(unit_property "$1.service" Result)" != success ]; then
        fix "$2 failed the last time" "Run: sudo $TOOLKIT_COMMAND logs $1"
    elif [ -z "$(unit_property "$1.service" ExecMainStartTimestamp)" ]; then
        look "$2 has not run since the server started" "Try it: sudo systemctl start $1"
    else
        ok "$2 ran without an error the last time"
    fi
}

audit_version() {
    local image images=()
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
    for image in "${images[@]}"; do
        # Behind the last slash, because a colon in front of it belongs to the port of a registry
        if [[ "${image##*/}" == *[:@]*[0-9]* ]]; then
            ok "$image is a fixed version"
        else
            fix "$image is no fixed version, so nobody can say what runs, or go back" "Name one, such as $(image_name "$image"):1.2.3"
        fi
    done
}

audit_secrets() {
    local entry name names=() secrets="$ENV_FILE"
    for entry in "${LIST_ENV[@]}"; do
        name="${entry%%=*}"
        # Only the name is printed. An empty value, or the path of a file with the secret, is fine.
        if [[ "${name^^}" =~ PASSWORD|PASSWD|SECRET|TOKEN|APIKEY|API_KEY|ACCESS_KEY|PRIVATE_KEY|CREDENTIAL|CONNECTIONSTRING ]] &&
            [ -n "${entry#*=}" ] && [[ "${name^^}" != *_FILE ]]; then names+=("$name"); fi
    done
    if [ "${#names[@]}" -gt 0 ]; then
        fix "These look like secrets, and every user of the server can read them in the unit: ${names[*]}" \
            "Move the lines from ENV in service.conf to a file that ENV_FILE names, and then run: sudo $TOOLKIT_COMMAND install $NAME"
    else
        ok "No secret in ENV of service.conf"
    fi
    [ -n "$secrets" ] || [ "$TYPE" != compose ] || [ ! -f "$(dirname "$COMPOSE_FILE")/.env" ] || secrets="$(dirname "$COMPOSE_FILE")/.env"
    if [ -n "$secrets" ]; then
        if [ -n "$(find -L "$secrets" -maxdepth 0 \( -perm /007 -o -perm /070 ! -group root \))" ]; then
            fix "Other users can read $secrets" "Run: sudo chmod 600 \"$secrets\""
        else
            ok "Only root can read $secrets"
        fi
    fi
}

audit_program() {
    local score
    if [ "$ACCOUNT" == root ]; then
        fix "It runs as root" "Remove ACCOUNT from service.conf: the installer then creates an account of its own"
    else
        ok "It runs as the account $ACCOUNT"
    fi
    if [ "${CONF[HARDENING]}" == no ]; then
        fix "The sandbox is off" "Remove HARDENING=no from service.conf. When something fails then: docs/hardening.md"
    else
        score=$(systemd-analyze security "$NAME.service" --no-pager 2> /dev/null | sed -n 's/.*exposure level for .*: \([0-9.]*\) .*/\1/p' || true)
        ok "The sandbox is on${score:+. systemd rates its rights with $score, from 0 for none to 10 for all}"
    fi
}

audit_containers() {
    local ids id name user caps readonly_root memory pids privileged log network volume
    if [ "$TYPE" == docker ]; then ids=$(docker ps -q --filter "label=$LABEL=$NAME"); else ids=$(docker ps -q --filter "label=com.docker.compose.project=$NAME"); fi
    if [ -z "$ids" ]; then
        # A job rests between its runs. For everything else, silence would look like "all fine".
        if [ -n "$TIMER_LINES" ]; then
            look "Its container exists only while the job runs, so its rights were not checked" "Run the audit again during a run"
        elif systemctl is-active --quiet "$NAME.service"; then
            fix "None of its containers runs at the moment, so their rights were not checked" "Run: sudo $TOOLKIT_COMMAND logs $NAME, and then the audit again"
        fi
    fi
    for id in $ids; do
        IFS='|' read -r name user caps readonly_root memory pids privileged network log < <(docker container inspect -f \
            '{{.Name}}|{{.Config.User}}|{{range .HostConfig.CapDrop}}{{.}} {{end}}|{{.HostConfig.ReadonlyRootfs}}|{{.HostConfig.Memory}}|{{.HostConfig.PidsLimit}}|{{.HostConfig.Privileged}}|{{.HostConfig.NetworkMode}}|{{.HostConfig.LogConfig.Type}} {{index .HostConfig.LogConfig.Config "max-size"}}' "$id")
        name="${name#/}"
        case "$user" in
            "" | 0 | 0:* | root | root:*) fix "$name runs as root" "Use an image with a user of its own, or" "$(option --user=10001:10001 'user: "10001:10001"')" ;;
            *) ok "$name runs as the user $user" ;;
        esac
        if [ "$privileged" == true ]; then
            fix "$name is privileged, which gives it the whole server" "Remove --privileged, and give it only what it needs"
        elif [[ "${caps^^}" != *ALL* ]]; then
            fix "$name has special rights of root" "$(option --cap-drop=ALL 'cap_drop: [ALL]')"
        else
            ok "$name has no special rights of root"
        fi
        if [ "$readonly_root" == true ]; then
            ok "$name cannot change its own files"
        else
            fix "$name can change its own files" "$(option '--read-only and DOCKER_OPTION=--tmpfs=/tmp' 'read_only: true and tmpfs: [/tmp]')"
        fi
        if [ "$memory" -gt 0 ]; then
            ok "$name can use at most $((memory / 1048576)) MB of memory"
        else
            fix "$name can use all the memory of the server" "$(option --memory=1g 'mem_limit: 1g')"
        fi
        # Docker prints <no value> or 0 without a limit.
        if [[ "$pids" =~ ^[1-9][0-9]*$ ]]; then
            ok "$name can start at most $pids processes"
        else
            fix "$name can start as many processes as it wants" "$(option --pids-limit=500 'pids_limit: 500')"
        fi
        volume=$(docker container inspect -f '{{range .Mounts}}{{.Source}} {{end}}' "$id")
        [[ "$volume" != *docker.sock* ]] || fix "$name can control Docker, and with it the whole server" "Remove the volume with docker.sock"
        [ "$network" != host ] || fix "$name uses the network of the server directly" "Remove the network \"host\" and publish its port with PORT=127.0.0.1:8080:8080"
        case "$log" in
            "json-file ") fix "The log of $name grows until the disk is full" "$(option --log-driver=local 'logging: { driver: local }')" ;;
        esac
        [ "$network" == host ] || audit_published "$id" "$name"
    done
}

# audit_published <id> <name>: who can reach the ports of a container
audit_published() {
    local entry open=()
    while read -r entry; do
        case "$entry" in "" | 127.* | ::1*) ;; *) open+=("$entry") ;; esac
    done < <(docker container inspect -f '{{range $port, $all := .NetworkSettings.Ports}}{{range $all}}{{.HostIp}} {{.HostPort}}{{"\n"}}{{end}}{{end}}' "$1")
    [ "${#open[@]}" -gt 0 ] || { ok "$2 can only be reached from this server"; return 0; }
    fix "Other computers reach $2 directly, without HTTPS, and Docker goes past the firewall: port $(printf '%s\n' "${open[@]##* }" | sort -u | paste -sd' ')" \
        "Publish it only on this server, 127.0.0.1:8080:8080, and put a reverse proxy in front: docs/reverse-proxy.md"
}

# The ports on which the account of the program listens. Whoever reaches one from outside goes past HTTPS.
audit_listening() {
    local uid port ports outside="" files=(/proc/net/tcp)
    # Others listen with the account root too.
    [ "$ACCOUNT" != root ] || return 0
    [ ! -r /proc/net/tcp6 ] || files+=(/proc/net/tcp6)
    # Lines of the kernel: address and port as hexadecimal numbers, 0A for "listens", and in column 8 the account. An address
    # of this server itself is 127.x.x.x, written backwards, also as a part of IPv6, or ::1. ss would be easier to read, but
    # not every server has it.
    uid=$(id -u "$ACCOUNT")
    ports=$(awk -v account="$uid" \
        '$4 == "0A" && $8 == account && $2 !~ /^(0000000000000000FFFF0000)?[0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F]7F:/ && $2 !~ /^00000000000000000000000001000000:/ { sub(/.*:/, "", $2); print $2 }' "${files[@]}" | sort -u)
    for port in $ports; do outside+=" $((16#$port))"; done
    if [ -n "$outside" ]; then
        fix "Other computers reach the application directly, without HTTPS: it listens in every network on port$outside" \
            "Let it listen on 127.0.0.1 only, for example with ENV=ASPNETCORE_URLS=http://127.0.0.1:8080, and put a reverse proxy in front"
    else
        ok "It listens only on this server"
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

# ---------------------------------------------------------------------------------------------------------------------
# The server
# ---------------------------------------------------------------------------------------------------------------------

audit_server() {
    local used path members settings
    if [ "$(timedatectl show -p NTPSynchronized --value 2> /dev/null)" == yes ]; then
        ok "The clock is synchronized"
    else
        fix "The clock is not synchronized: sign-ins and certificates can fail" "Run: sudo timedatectl set-ntp true, or install chrony"
    fi
    if [ -d /var/log/journal ]; then
        ok "The logs survive a restart of the server"
    else
        fix "The logs are gone after a restart of the server" \
            "Run: sudo mkdir -p /var/log/journal && sudo systemd-tmpfiles --create --prefix /var/log/journal && sudo systemctl restart systemd-journald && sudo journalctl --flush"
    fi
    for path in / /var; do
        [ "$path" == / ] || [ "$(stat -c %d "$path")" != "$(stat -c %d /)" ] || continue
        used=$(df --output=pcent "$path" | tail -n 1 | tr -dc 0-9)
        if [ "$used" -lt 80 ]; then ok "The disk of $path is $used % full"; else fix "The disk of $path is $used % full" "Find what is large: sudo du -xh $path --max-depth=3 | sort -h | tail"; fi
    done

    if has apt-config; then
        if [ "$(apt-config dump --format '%v' APT::Periodic::Unattended-Upgrade 2> /dev/null)" == 1 ]; then
            ok "Security updates are installed by themselves"
        else
            fix "Security updates are not installed by themselves" "Run: sudo apt install unattended-upgrades && sudo dpkg-reconfigure -plow unattended-upgrades"
        fi
    elif has dnf; then
        if systemctl is-enabled --quiet dnf-automatic.timer 2> /dev/null || systemctl is-enabled --quiet dnf-automatic-install.timer 2> /dev/null ||
            systemctl is-enabled --quiet dnf5-automatic.timer 2> /dev/null; then
            ok "dnf looks for updates by itself. Whether it installs them: /etc/dnf/automatic.conf"
        else
            fix "Security updates are not installed by themselves" "Run: sudo dnf install dnf-automatic && sudo systemctl enable --now dnf-automatic-install.timer"
        fi
    fi
    [ ! -e /var/run/reboot-required ] || fix "An update waits for a restart of the server" "Plan one: sudo reboot"

    settings=""
    ! has ufw || settings=$(ufw status 2> /dev/null || true)
    if grep -q '^Status: active' <<< "$settings" || systemctl is-active --quiet firewalld ||
        { systemctl is-active --quiet nftables && grep -qE 'drop|reject' <<< "$(nft list ruleset 2> /dev/null || true)"; }; then
        ok "A firewall is active"
    else
        look "ufw, firewalld and nftables are off" "Fine when the network in front of the server lets only HTTPS and SSH through"
    fi
    if has sshd; then
        settings=$(sshd -T 2> /dev/null || true)
        if grep -qx 'passwordauthentication yes' <<< "$settings"; then
            fix "SSH accepts passwords, which can be guessed" "Sign in with a key, and then set: PasswordAuthentication no"
        elif [ -n "$settings" ]; then
            ok "SSH accepts no passwords"
        fi
    fi
    members=$(getent group docker | cut -d: -f4 || true)
    [ -z "$members" ] || look "These accounts control Docker, and with it the whole server: $members" "Run for each that is no administrator: sudo gpasswd -d ACCOUNT docker"
}

main() {
    local config=./service.conf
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
    audit_server
    if [ -z "$TIMER_LINES" ]; then
        echo
        echo "Only a person can tell"
        look "From another computer, https://YOUR-NAME works, and http:// leads there"
        look "A backup was restored, and the application worked with it"
        look "Somebody gets a message when the application is down, tried by stopping it"
        look "The next version was tried on another server first"
    fi
    echo
    if [ "$FIXES" -eq 0 ]; then
        echo "Nothing to fix. $LOOKS to look at."
    else
        echo "$FIXES to fix, $LOOKS to look at. When one is that way on purpose, write the reason into service.conf."
        exit 1
    fi
}

main "$@"
