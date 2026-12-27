#!/usr/bin/env bash
# Shows what an application that was set up step by step, and this server, still need for production. Changes nothing.
#
#   sudo production-check.sh NAME ADDRESS
#   sudo production-check.sh my-app https://app.example.com/health
#
# It works for a service of docs/by-hand/linux.md and for containers of docs/by-hand/docker.md. ADDRESS is what a visitor uses.
#
#   ok    is fine
#   FIX   should be repaired. The line below says how
#   LOOK  a script cannot know this. Somebody has to look
#
# Exit codes: 0 = nothing to fix, 1 = something to fix, 2 = it could not check.
set -Eeuo pipefail
# Something unexpected is no result: without this, a check that breaks would look like "something to fix".
trap 'echo "ERROR: the check broke off in line $LINENO of ${BASH_SOURCE[0]}. What is above is not complete." >&2; exit 2' ERR

LIB=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../linux/lib" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$LIB/common.sh"
# shellcheck source=linux/lib/config.sh
. "$LIB/config.sh"
# shellcheck source=linux/lib/checks.sh
. "$LIB/checks.sh"
# shellcheck source=linux/lib/audit.sh
. "$LIB/audit.sh"

[ "$#" -eq 2 ] || fail "This needs a name and the address that visitors use." "sudo $0 my-app https://app.example.com/health"
NAME=$1 ADDRESS=$2
require_name "$NAME"
[[ "$ADDRESS" =~ ^https://([A-Za-z0-9.-]+)(:([0-9]+))?(/[^[:space:]]*)?$ ]] ||
    fail "'$ADDRESS' is not an address that starts with https://" "No HTTPS yet? docs/by-hand/https.md"
HOST=${BASH_REMATCH[1]} PORT=${BASH_REMATCH[3]:-443}
need_root
! is_ours "$NAME" || fail "$NAME was installed with a service.conf." "Run: sudo $TOOLKIT_COMMAND audit $NAME"
for tool in curl openssl; do has "$tool" || fail "This needs $tool. Install it first."; done

FOLDER=/opt/$NAME
UNIT=$UNIT_DIR/$NAME.service
# The functions of audit.sh read these.
# shellcheck disable=SC2034
COMPOSE_FILE=$FOLDER/compose.yaml TIMER_LINES="" ACCOUNT="" TYPE=""
if [ -f "$UNIT" ]; then
    TYPE=program
elif [ -f "$COMPOSE_FILE" ]; then
    TYPE=compose
    find_docker
    docker version > /dev/null 2>&1 || fail "The Docker engine does not answer." "Start it with: sudo systemctl enable --now docker"
else
    fail "There is neither $UNIT nor $COMPOSE_FILE."
fi

show_log() {
    if [ "$TYPE" == compose ] && [ "$1" == "$NAME" ]; then echo "sudo docker compose -p $1 logs"; else echo "sudo journalctl -u $1 -n 50"; fi
}

# ---------------------------------------------------------------------------------------------------------------------
# A service of systemd
# ---------------------------------------------------------------------------------------------------------------------

check_service() {
    local entry names=() file score
    audit_running
    if [[ "$(readlink "$FOLDER/current" || true)" == releases/* ]]; then
        ok "Each version has a folder of its own, so going back is possible"
    else
        fix "$FOLDER/current does not lead to a folder below releases, so there is no way back after an update" "See: docs/by-hand/linux.md, step 2"
    fi

    # systemd prints all of them in one line, also those from other files: A=1 "B=with a space". The first character of a value is enough.
    while IFS= read -r entry; do ! is_open_secret "$entry" || names+=("${entry%%=*}"); done < <(
        unit_property "$NAME.service" Environment | grep -oE '(^| )"?[A-Za-z_][A-Za-z0-9_]*=[^ ]?' | tr -d ' "' || true)
    if [ "${#names[@]}" -gt 0 ]; then
        fix "These look like secrets, and every user of the server can read them in the service file: ${names[*]}" \
            "Move them to $FOLDER/$NAME.env, and then run: sudo systemctl daemon-reload && sudo systemctl restart $NAME"
    else
        ok "No secret in the service file"
    fi
    while IFS= read -r file; do [ ! -f "$file" ] || audit_secret_file "$file"; done < <(unit_property "$NAME.service" EnvironmentFiles | sed 's/ (ignore_errors=.*//')

    ACCOUNT=$(unit_property "$NAME.service" User)
    if [ -z "$ACCOUNT" ] || [ "$ACCOUNT" == root ] || [ "$ACCOUNT" == 0 ]; then
        fix "It runs as root" "Create an account, and name it in $UNIT with User=. See: docs/by-hand/linux.md, step 2"
    else
        ok "It runs as the account $ACCOUNT"
        [ ! -d "$FOLDER/current/" ] || audit_readers "$FOLDER/current/" "$FOLDER" "$ACCOUNT"
        [ "$RUNNING" == no ] || audit_listening
    fi
    score=$(systemd-analyze security "$NAME.service" --no-pager 2> /dev/null | sed -n 's/.*exposure level for .*: \([0-9.]*\) .*/\1/p' || true)
    if [ -z "$score" ]; then
        look "This version of systemd does not rate the rights of the service"
    elif awk -v score="$score" 'BEGIN { exit !(score < 3) }'; then
        ok "It has few rights: systemd rates them with $score, from 0 for none to 10 for all"
    else
        fix "It has more rights than it needs: systemd rates them with $score, from 0 for none to 10 for all" "Take the lines of by-hand/linux/my-app.service. What each one does: docs/hardening.md"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# Containers
# ---------------------------------------------------------------------------------------------------------------------

check_containers() {
    local ids id name state restart health code images=() file entry names=() ofProject="label=com.docker.compose.project=$NAME"
    ids=$(docker ps -q --filter "$ofProject")
    if [ -z "$ids" ]; then
        fix "None of its containers runs" "Run: $(show_log "$NAME")"
    else
        if systemctl is-enabled --quiet docker.service || systemctl is-enabled --quiet docker.socket; then
            ok "Docker starts with the server"
        else
            fix "Docker does not start with the server" "Run: sudo systemctl enable docker"
        fi
        # Also those that have stopped, but not what somebody started once with "docker compose run"
        for id in $(docker ps -aq --filter "$ofProject" --filter label=com.docker.compose.oneoff=False); do
            IFS='|' read -r name state code restart health < <(docker container inspect -f \
                '{{.Name}}|{{.State.Status}}|{{.State.ExitCode}}|{{.HostConfig.RestartPolicy.Name}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$id")
            name=${name#/}
            if [ "$state $code $restart" == "exited 0 no" ]; then
                look "$name has ended without an error" "Fine when it only prepares something for the others"
                continue
            fi
            case "$restart" in
                always | unless-stopped) ok "$name comes back after a crash and after a restart of the server" ;;
                *) fix "$name does not come back after a restart of the server" "Add to the service in $COMPOSE_FILE: restart: unless-stopped" ;;
            esac
            case "$state $health" in
                "running healthy") ok "$name is healthy" ;;
                "running ") fix "$name has no health check, so an update that does not work is not noticed" "Add one: the last lines of by-hand/docker/compose.yaml show how" ;;
                *) fix "$name is $state${health:+, and its health check says $health}" "Run: $(show_log "$NAME")" ;;
            esac
        done
    fi
    mapfile -t images < <(compose_images "$COMPOSE_FILE")
    [ "${#images[@]}" -eq 0 ] || audit_images "${images[@]}"
    # "NAME: value" and "- NAME=value". A value that starts with $ comes from somewhere else.
    while IFS= read -r entry; do ! is_open_secret "$entry" || names+=("${entry%%=*}"); done < <(
        sed -nE 's/^[[:space:]]*(-[[:space:]]+)?["'\'']?([A-Za-z_][A-Za-z0-9_]*)["'\'']?(:[[:space:]]+|=)["'\'']?([^]["'\''{}$#[:space:]]).*/\2=\4/p' "$COMPOSE_FILE")
    if [ "${#names[@]}" -gt 0 ]; then
        fix "These look like secrets in $COMPOSE_FILE: ${names[*]}" "Move them to $FOLDER/$NAME.env, and name that file with env_file. See: by-hand/docker/compose.yaml"
    else
        ok "No secret in compose.yaml"
    fi
    for file in "$FOLDER"/*.env "$FOLDER/.env"; do [ ! -f "$file" ] || audit_secret_file "$file"; done
    [ -z "$ids" ] || audit_containers
}

# ---------------------------------------------------------------------------------------------------------------------
# What visitors see
# ---------------------------------------------------------------------------------------------------------------------

check_address() {
    local problem here="" to="$HOST:$PORT" leads certificate
    # Some networks do not let a server reach its own public address. Then the question goes to the proxy on this server.
    if ! problem=$(curl --noproxy '*' --fail --silent --show-error --location --max-time 10 --output /dev/null "$ADDRESS" 2>&1); then
        if curl --noproxy '*' --fail --silent --location --max-time 10 --output /dev/null --resolve "$HOST:$PORT:127.0.0.1" "$ADDRESS"; then
            here=" on this server"
            to="127.0.0.1:$PORT"
            look "$ADDRESS does not work from here: ${problem:-no answer}" "The proxy on this server answers. Many networks do not let a server reach its own public address: ask from another computer"
        else
            fix "$ADDRESS does not work: ${problem:-no answer}" "See: docs/by-hand/https.md, or docs/by-hand/https-apache.md"
            return 0
        fi
    fi
    ok "$ADDRESS answers$here, with a certificate that is accepted"
    certificate=$(timeout 10 openssl s_client -connect "$to" -servername "$HOST" < /dev/null 2> /dev/null || true)
    if openssl x509 -noout -checkend $((14 * 86400)) <<< "$certificate" > /dev/null 2>&1; then
        ok "The certificate is good for more than 14 days"
    else
        fix "The certificate ends within 14 days" "With Let's Encrypt, this shows why: sudo certbot renew --dry-run. Otherwise, ask your company for a new one"
    fi
    if [ -d "/etc/letsencrypt/live/$HOST" ]; then
        if systemctl is-active --quiet certbot.timer certbot-renew.timer snap.certbot.renew.timer; then
            ok "The certificate renews itself"
        else
            fix "Nothing renews the certificate" "Run: sudo systemctl enable --now certbot-renew.timer, or certbot.timer on Ubuntu and Debian"
        fi
    fi
    [ "$PORT" == 443 ] || return 0
    leads=$(curl --noproxy '*' --silent --max-time 10 --output /dev/null --write-out '%{redirect_url}' ${here:+--resolve "$HOST:80:127.0.0.1"} "http://$HOST/" || true)
    if [[ "$leads" == https://* ]]; then
        ok "http://$HOST leads to HTTPS"
    else
        fix "http://$HOST does not lead to HTTPS" "The configuration in reverse-proxy/ does it. See: docs/by-hand/https.md"
    fi
}

# check_job <name> <what to call it> <guide>: a job of the guides, and whether somebody hears of it when it does not run
check_job() {
    if [ ! -f "$UNIT_DIR/$1.timer" ]; then
        look "There is no job named $1" "If $NAME keeps data, and nothing else copies it: $3"
        return 0
    fi
    audit_job "$1" "$2"
    # YOUR-ID is the example in the file
    if awk '/^ExecStartPost=.*curl/ && !/YOUR-ID/ { found = 1 } END { exit !found }' "$UNIT_DIR/$1.service"; then
        ok "$2 reports to your monitoring"
    else
        look "Nobody gets a message when $1 does not run any more" "See: docs/by-hand/go-live-linux.md, step 2"
    fi
}

echo "$NAME"
if [ "$TYPE" == program ]; then check_service; else check_containers; fi
echo
echo "What visitors see"
check_address
echo
echo "The backup"
if [ "$TYPE" == program ]; then
    check_job "$NAME-backup" "The backup" "docs/by-hand/linux.md, step 7"
else
    check_job "$NAME-backup" "The copy on this server" "docs/by-hand/docker.md, step 6"
    check_job "$NAME-offsite" "The copy in another place" "docs/by-hand/docker.md, step 7"
fi
echo
echo "This server"
if [ "$TYPE" == program ]; then audit_server "$FOLDER" "/var/lib/$NAME"; else audit_server "$FOLDER" "$(docker info -f '{{.DockerRootDir}}')"; fi
echo
audit_person
audit_end "write the reason where the next person finds it"
