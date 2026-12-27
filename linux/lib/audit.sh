# shellcheck shell=bash
# What audit.sh, for a service with a service.conf, and by-hand/linux/production-check.sh, for one that was set up step by step, look at in
# the same way. Changes nothing. The script that loads this defines show_log <name>, which prints the command for the log of a service, and
# sets NAME, TYPE, ACCOUNT, COMPOSE_FILE and TIMER_LINES as load_config does. SET_PORT and SET_ENV are what service.conf wants in front of an
# example.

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

# is_open_secret <NAME=value>: whether it looks like a secret that everybody can read. Print only its name. An empty value, or the
# path of a file with the secret, is fine.
is_open_secret() {
    local name="${1%%=*}"
    name="${name^^}"
    [[ "$name" =~ PASSWORD|PASSWD|SECRET|TOKEN|APIKEY|API_KEY|ACCESS_KEY|PRIVATE_KEY|CREDENTIAL|CONNECTIONSTRING ]] && [ -n "${1#*=}" ] && [[ "$name" != *_FILE ]]
}

audit_secret_file() { # <file>
    if [ -n "$(find -L "$1" -maxdepth 0 \( -perm /007 -o -perm /070 ! -group root \))" ]; then
        fix "Other users can read $1" "Run: sudo chmod 600 \"$1\""
    else
        ok "Only root can read $1"
    fi
}

# audit_readers <folder with the program> <folder of the application> <account> [ACCOUNT of service.conf]: whether every user of the server can
# read the program. The folders above count too.
audit_readers() {
    local program group others why=()
    [ "$3" != root ] || return 0
    program=$(realpath "$1")
    case "$(open_for_all "$program")" in
        no)
            group=$(stat -Lc %g "$2")
            others=$({ getent group "$group" | cut -d: -f4 | tr , '\n'; getent passwd | awk -F: -v group="$group" '$4 == group { print $1 }'; } |
                sort -u | grep -vxF -e "" -e root -e "$3" | paste -sd' ' || true)
            if [ -z "$others" ]; then
                ok "Only root and the account $3 can read the program"
            else
                look "Not only root and the account $3 can read the program, but also others in the group $(stat -Lc %G "$2"): $others" \
                    "Fine when they should. Otherwise take them out of this group"
            fi ;;
        yes)
            mapfile -t why < <(why_open "$program" "$2" "$3" "${4:-}")
            [ "${#why[@]}" -gt 0 ] || why=("Run: $(close_command "$2" "$3")"
                "Then only root and the account $3 can open this folder. If another program reads files in there, move those out first")
            fix "Every user of this server can read the program in $program" "${why[@]}" ;;
        *) look "Who can read the program in $program was not checked, because setpriv failed" "The reason: sudo setpriv --reuid=65533 --regid=65533 --clear-groups true" ;;
    esac
}

# Whether the service runs, and will run after a restart of the server. Sets RUNNING to yes or no.
audit_running() {
    local restarts
    RUNNING=no
    # shellcheck disable=SC2153 # load_config sets NAME
    if ! systemctl is-active --quiet "$NAME.service"; then
        fix "It does not run" "Run: $(show_log "$NAME")"
        return 0
    fi
    # shellcheck disable=SC2034 # the scripts use it
    RUNNING=yes
    ok "It runs"
    if systemctl is-enabled --quiet "$NAME.service"; then
        ok "It starts with the server"
    else
        fix "It does not start with the server" "Run: sudo systemctl enable $NAME"
    fi
    restarts=$(unit_property "$NAME.service" NRestarts)
    [ "$restarts" -eq 0 ] || look "It has crashed and was started again $restarts times" "The reason: $(show_log "$NAME")"
}

# audit_job <name> <what to call it>
audit_job() {
    if ! systemctl is-active --quiet "$1.timer"; then
        fix "$2 is not scheduled at the moment" "Run: sudo systemctl enable --now $1.timer"
    elif [ "$(unit_property "$1.service" Result)" != success ]; then
        fix "$2 failed the last time" "Run: $(show_log "$1")"
    elif [ -z "$(unit_property "$1.service" ExecMainStartTimestamp)" ]; then
        look "$2 has not run since the server started" "Try it: sudo systemctl start $1"
    else
        ok "$2 ran without an error the last time"
    fi
}

audit_images() { # <image>...
    local image
    for image in "$@"; do
        # Behind the last slash, because a colon in front of it belongs to the port of a registry
        if [[ "${image##*/}" == *[:@]*[0-9]* ]]; then
            ok "$image is a fixed version"
        else
            fix "$image is no fixed version, so nobody can say what runs, or go back" "Name one, such as $(image_name "$image"):1.2.3"
        fi
    done
}

# ---------------------------------------------------------------------------------------------------------------------
# Containers
# ---------------------------------------------------------------------------------------------------------------------

# option <for TYPE=docker> <for compose.yaml>: the line that repairs a container, in the file where it belongs
option() {
    if [ "$TYPE" == docker ]; then echo "Add to service.conf: DOCKER_OPTION=$1"; else echo "Add to the service in $(basename "$COMPOSE_FILE"): $2"; fi
}

audit_containers() {
    local ids id name user caps readonly_root memory pids privileged log network volume
    if [ "$TYPE" == docker ]; then ids=$(docker ps -q --filter "label=$LABEL=$NAME"); else ids=$(docker ps -q --filter "label=com.docker.compose.project=$NAME"); fi
    if [ -z "$ids" ]; then
        # A job rests between its runs. For everything else, silence would look like "all fine".
        if [ -n "$TIMER_LINES" ]; then
            look "Its container exists only while the job runs, so its rights were not checked" "Run the audit again during a run"
        elif systemctl is-active --quiet "$NAME.service"; then
            fix "None of its containers runs at the moment, so their rights were not checked" "Run: $(show_log "$NAME"), and then the audit again"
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
        [ "$network" != host ] || fix "$name uses the network of the server directly" "Remove the network \"host\" and publish its port ${SET_PORT:-as }127.0.0.1:8080:8080"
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
            "Let it listen on 127.0.0.1 only, for example with ${SET_ENV:-}ASPNETCORE_URLS=http://127.0.0.1:8080, and put a reverse proxy in front"
    else
        ok "It listens only on this server"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# The server
# ---------------------------------------------------------------------------------------------------------------------

# audit_server [folder of the application]...: also looks at the disks of these folders
audit_server() {
    local used path members settings
    local -A disks=()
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
    for path in / /var "$@"; do
        [ -d "$path" ] && [ -z "${disks[$(stat -c %d "$path")]:-}" ] || continue
        disks[$(stat -c %d "$path")]=seen
        used=$(df --output=pcent "$path" | tail -n 1 | tr -dc 0-9)
        [ -n "$used" ] || continue # not every file system knows it
        if [ "$used" -lt 80 ]; then ok "The disk of $path is $used % full"; else fix "The disk of $path is $used % full" "Find what is large: sudo du -xh \"$path\" --max-depth=3 | sort -h | tail"; fi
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

audit_person() {
    echo "Only a person can tell"
    look "From another computer, https://YOUR-NAME works, and http:// leads there"
    look "A backup was restored, and the application worked with it"
    look "Somebody gets a message when the application is down, tried by stopping it"
    look "The next version was tried on another server first"
}

# audit_end <what to do about an exception>: the last line, and the exit code
audit_end() {
    echo
    if [ "$FIXES" -eq 0 ]; then
        echo "Nothing to fix. $LOOKS to look at."
    else
        echo "$FIXES to fix, $LOOKS to look at. When one is that way on purpose, $1."
        exit 1
    fi
}
