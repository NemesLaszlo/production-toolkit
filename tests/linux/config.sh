#!/usr/bin/env bash
# Tests how service.conf is read and which units come out of it. Needs systemd-analyze, but no root and no Docker.
#   tests/linux/config.sh [filter]
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
chmod 755 "$WORK"
printf '#!/bin/sh\n' > "$WORK/app"
chmod 755 "$WORK/app"
echo 'services: {}' > "$WORK/compose.yaml"

# conf <line...>: writes service.conf
conf() { printf '%s\n' "$@" > "$WORK/service.conf"; }
print() { "$INSTALL" --config "$WORK/service.conf" --print; }
program() { conf NAME=app TYPE=program COMMAND=./app "$@"; }
docker_conf() { conf NAME=app TYPE=docker IMAGE=nginx:1 "$@"; }

test_program_gets_its_own_account_and_hardening() {
    program ARGUMENT=--port ARGUMENT=5000
    expect "ExecStart=\"$WORK/app\" \"--port\" \"5000\"" print
    expect "User=app" print
    expect "ProtectSystem=strict" print
    expect "SystemCallFilter=@system-service" print
    expect "CapabilityBoundingSet=" print
    expect "Restart=always" print
    expect "RestartPreventExitStatus=78" print
}

test_special_characters_reach_the_program_unchanged() {
    # systemd itself runs the line and shows what the program receives, see also the program tests
    program 'ARGUMENT=a "b" $HOME 100% \n' 'ENV=TEXT=50% "x" $y \z'
    expect '"a \"b\" $$HOME 100%% \\n"' print
    expect 'Environment="TEXT=50%% \"x\" $y \\z"' print
}

test_windows_line_ends_and_byte_order_mark() {
    printf '\xef\xbb\xbfNAME=app\r\nTYPE=program\r\nCOMMAND=./app\r\n' > "$WORK/service.conf"
    expect "User=app" print
}

test_values_keep_separators_at_their_end() {
    program 'ARGUMENT=a|b|' 'ARGUMENT=x=y='
    expect '"a|b|" "x=y="' print
}

test_linux_key_wins_and_windows_key_is_ignored() {
    program LINUX_ARGUMENT=linux ARGUMENT=both WINDOWS_ARGUMENT=windows WINDOWS_COMMAND=app.exe
    expect "ExecStart=\"$WORK/app\" \"linux\""$'\n' print
}

test_working_folder_is_where_the_program_starts() {
    mkdir -p "$WORK/releases/1.0.0"
    program WORKING_FOLDER=./releases/1.0.0 ARGUMENT=secret
    expect "WorkingDirectory=$WORK/releases/1.0.0" print
    expect "# Runs: ./releases/1.0.0" print
    program WORKING_FOLDER=./releases/2.0.0
    refuse 2 "WORKING_FOLDER $WORK/releases/2.0.0 does not exist" print
    program WORKING_FOLDER=./releases/1.0.0 WRITABLE_PATH=./releases
    refuse 2 "contains the program" print
    docker_conf WORKING_FOLDER=./x
    refuse 2 "WORKING_FOLDER cannot be used with TYPE=docker" print
}

test_iis_is_only_for_windows() {
    conf NAME=app TYPE=iis SITE_FOLDER=./site HOST_NAME=app.example.com
    refuse 2 "TYPE=iis works only on Windows" print
    program WINDOWS_TYPE=iis WINDOWS_SITE_FOLDER=./site
    expect "User=app" print
    program HOST_NAME=app.example.com
    refuse 2 "HOST_NAME cannot be used with TYPE=program" print
}

new() { "$TOOLKIT" new my-app --folder "$WORK/new" "$@" < /dev/null; }

test_new_writes_a_strict_file_that_the_installer_accepts() {
    trap 'rm -rf "$WORK/new"' EXIT
    new --image registry.example.com:5000/me/my-app:1355 --port 8081:80 --health /health --data /data > /dev/null
    local out part
    out=$("$INSTALL" --config "$WORK/new/service.conf" --print)
    for part in '"127.0.0.1:8081:80"' '"my-app-data:/data"' '"DATA_FOLDER=/data"' '"--cap-drop=ALL"' '"--read-only"' '"--memory=1g"' '"--pids-limit=500"' "my-app.env"; do
        [[ "$out" == *"$part"* ]] || die "$part is missing: $out"
    done
    grep -qx "HEALTH_URL=http://127.0.0.1:8081/health" "$WORK/new/service.conf" || die "$(cat "$WORK/new/service.conf")"
}

test_new_knows_how_programs_start() {
    trap 'rm -rf "$WORK/new"' EXIT
    local file lines
    while IFS='|' read -r file lines; do
        rm -rf "$WORK/new"
        new --program "releases/1.0.0/$file" --port 8080 > /dev/null
        [ "$(grep -E '^(COMMAND|ARGUMENT|WORKING_FOLDER|ENV)=' "$WORK/new/service.conf" | paste -sd' ')" == "$lines" ] || die "$file: $(cat "$WORK/new/service.conf")"
    done << 'EOT'
app|WORKING_FOLDER=./releases/1.0.0 COMMAND=./releases/1.0.0/app ENV=PORT=8080
app.dll|WORKING_FOLDER=./releases/1.0.0 COMMAND=dotnet ARGUMENT=app.dll ENV=ASPNETCORE_URLS=http://127.0.0.1:8080
app.jar|WORKING_FOLDER=./releases/1.0.0 COMMAND=java ARGUMENT=-jar ARGUMENT=app.jar ENV=SERVER_PORT=8080 ENV=SERVER_ADDRESS=127.0.0.1
app.js|WORKING_FOLDER=./releases/1.0.0 COMMAND=node ARGUMENT=app.js ENV=PORT=8080
app.py|WORKING_FOLDER=./releases/1.0.0 COMMAND=python3 ARGUMENT=app.py ENV=PORT=8080
EOT
    rm -rf "$WORK/new"
    new --program releases/1.0.0/app --data ./data > /dev/null
    grep -qx "ENV=DATA_FOLDER=$(realpath "$WORK")/new/data" "$WORK/new/service.conf" || die "$(cat "$WORK/new/service.conf")"
}

test_new_names_the_folder_when_it_is_not_below_opt() {
    trap 'rm -rf "$WORK/new"' EXIT
    expect "toolkit.sh check $WORK/new" new --image nginx:1 --port 08080
    grep -qx "PORT=127.0.0.1:8080:8080" "$WORK/new/service.conf" || die "$(cat "$WORK/new/service.conf")"
}

test_new_refuses_what_would_not_work() {
    refuse 2 "registry.example.com:5000/app:1.2.3" new --image registry.example.com:5000/app
    refuse 2 "cannot be used safely" "$TOOLKIT" new my-app --folder "$WORK/a:b" --compose
    refuse 2 "names no fixed version" new --image nginx
    refuse 2 "names no fixed version" new --image nginx:latest
    refuse 2 "names no fixed version" new --image registry.example.com:5000/nginx
    refuse 2 "is not a port" new --image nginx:1 --port 0
    refuse 2 "is not a port" new --image nginx:1 --port 8080:99999
    refuse 2 "is not an address" new --image nginx:1 --health health
    refuse 2 "is not a folder in the container" new --image nginx:1 --data data
    refuse 2 "Control characters" new --image nginx:1 --health $'/\nACCOUNT=root'
    refuse 2 "only one of" new --image nginx:1 --compose
    refuse 2 "is not a name" "$TOOLKIT" new My_App --compose
    [ ! -e "$WORK/new" ] || die "a refused command left a folder"
}

test_names_and_paths_find_the_same_file() {
    program
    expect "User=app" "$TOOLKIT" show "$WORK"
    expect "User=app" "$TOOLKIT" show "$WORK/service.conf"
    refuse 2 "there is no /opt/not-there/service.conf" "$TOOLKIT" show not-there
    refuse 2 "Unknown command" "$TOOLKIT" instal app
    refuse 2 "Which one?" "$TOOLKIT" install
    expect "The first time:" "$TOOLKIT"
    ln -sfn "$TOOLKIT" "$WORK/link"
    expect "User=app" "$WORK/link" show "$WORK"
}

test_typing_errors_are_refused() {
    program COMAND=x
    refuse 2 "line 4: unknown key COMAND" print
    program WINDOWS_PROT=x
    refuse 2 "unknown key WINDOWS_PROT" print
    program NAME=other
    refuse 2 "NAME is set twice" print
    program "just text"
    refuse 2 "line 4: expected KEY=value" print
    program HARDENING=maybe
    refuse 2 "HARDENING must be yes or no" print
    program STOP_TIMEOUT=30s
    refuse 2 "STOP_TIMEOUT must be a whole number" print
    for code in 0 256; do
        program NO_RESTART_EXIT_CODE=$code
        refuse 2 "NO_RESTART_EXIT_CODE must be between 1 and 255" print
    done
}

test_names_that_break_something_are_refused() {
    local name
    for name in "" App my_app ../x "a b" 1app a123456789012345678901234567890x; do
        conf "NAME=$name" TYPE=program COMMAND=./app
        refuse 2 "NAME must be" print
    done
}

test_keys_without_effect_are_refused() {
    program IMAGE=nginx
    refuse 2 "IMAGE cannot be used with TYPE=program" print
    docker_conf WRITABLE_PATH=./data
    refuse 2 "WRITABLE_PATH cannot be used with TYPE=docker" print
    conf NAME=app TYPE=compose "SCHEDULE=daily 03:00"
    refuse 2 "SCHEDULE cannot be used with TYPE=compose" print
    program JOB_TIMEOUT=5
    refuse 2 "JOB_TIMEOUT needs SCHEDULE" print
}

test_writable_path_cannot_hold_the_program() {
    program WRITABLE_PATH=.
    refuse 2 "contains the program or service.conf" print
    program WRITABLE_PATH=/
    refuse 2 "contains the program or service.conf" print
    ln -sfn /etc "$WORK/link"
    program WRITABLE_PATH=./link
    refuse 2 "is a symbolic link" print
    program WRITABLE_PATH=./app-data
    expect "ReadWritePaths=\"$WORK/app-data\"" print
}

test_error_does_not_show_the_value_of_a_variable() {
    program "ENV=my password=secret123"
    refuse 2 "ENV line" print
    ! grep -q secret123 <<< "$(print 2>&1)" || die "the value is in the message"
}

test_docker_arguments() {
    docker_conf PORT=127.0.0.1:8080:80 VOLUME=data:/data VOLUME=./app:/app:ro DOCKER_OPTION=--memory=1g ARGUMENT=serve
    expect "\"--publish\" \"127.0.0.1:8080:80\" \"--volume\" \"data:/data\" \"--volume\" \"$WORK/app:/app:ro\" \"--memory=1g\" \"nginx:1\" \"serve\"" print
    expect '"--security-opt" "no-new-privileges"' print
    expect "Requires=docker.service" print
}

test_docker_mistakes_are_refused() {
    docker_conf VOLUME=./missing.json:/app/settings.json
    refuse 2 "missing.json does not exist" print
    docker_conf VOLUME=site/html:/html
    refuse 2 "A path starts with ./ or /" print
    docker_conf PORT=80
    refuse 2 "PORT '80'" print
    local option
    for option in --restart=always -d -itd -lproduction-toolkit.service=other --label-file=x; do
        docker_conf "DOCKER_OPTION=$option"
        refuse 2 "the toolkit manages it" print
    done
    docker_conf "DOCKER_OPTION=-eMODE=d" "DOCKER_OPTION=--label=mine=1" "DESCRIPTION=C:\\data\\"
    refuse 2 "must not end with a backslash" print
    docker_conf "DOCKER_OPTION=-eMODE=d" "DOCKER_OPTION=--label=mine=1"
    expect '"--label=mine=1"' print
    docker_conf "DOCKER_OPTION=memory=1g"
    refuse 2 "must start with a hyphen" print
}

test_schedules() {
    program "SCHEDULE=daily 03:00"
    expect "OnCalendar=*-*-* 03:00:00" print
    expect "Type=oneshot" print
    program "SCHEDULE=weekly Mon,Thu 23:59"
    expect "OnCalendar=Mon,Thu *-*-* 23:59:00" print
    program "SCHEDULE=every 15m" JOB_TIMEOUT=10
    expect "OnUnitActiveSec=15min" print
    expect "TimeoutStartSec=10min" print
    local schedule
    for schedule in daily "daily 24:00" "daily 3:00" "weekly Monday 03:00" "every 0m" "every 5s" "*/5 * * * *"; do
        program "SCHEDULE=$schedule"
        refuse 2 "is not understood" print
    done
}

# The installer waits when a restart was caused by a container that still has the name, and for no other reason.
test_leftover_container_excuses_only_its_own_restarts() {
    # shellcheck disable=SC2034 # the function reads them
    local LOG="" PROJECT="" RESTARTS=1 NAME=my-app TYPE=compose STARTED=0
    eval "$(sed -n '/^is_leftover_container()/,/^}/p' "$REPO/linux/install.sh")"
    # shellcheck disable=SC2329 # the function calls them
    {
        journalctl() { [ "$1" == --sync ] || echo "$LOG"; }
        service_property() { echo "$RESTARTS"; }
        docker() { [ -n "$PROJECT" ] && echo "$PROJECT"; }
    }
    local taken='Conflict. The container name "/my-app-web-1" is already in use by container "0a"'
    local again='my-app.service: Scheduled restart job, restart counter is at 1.'
    LOG="$taken"$'\n'"$again"
    is_leftover_container || die "it does not wait for the leftover container"
    LOG="$taken"$'\n'"$again"$'\n'"the program crashed"$'\n'"$again"
    ! is_leftover_container || die "a crash after the conflict is excused"
    LOG="the program crashed"$'\n'"$again"$'\n'"$taken"$'\n'"$again"
    ! is_leftover_container || die "a crash before the conflict is excused"
    LOG="$taken"$'\n'"$again"
    RESTARTS=4 PROJECT=my-app
    is_leftover_container || die "it gives up although the container is its own"
    PROJECT=other
    ! is_leftover_container || die "it waits for the container of somebody else"
    # shellcheck disable=SC2034
    TYPE=docker
    ! is_leftover_container || die "it is only about Compose"
}

test_systemd_accepts_every_unit() {
    local out file
    for file in program docker compose job; do
        "$INSTALL" --config "$REPO/examples/$file/service.conf" --print > "$WORK/out"
        awk -v dir="$WORK" '/^### /{ n = split($2, p, "/"); file = dir "/" p[n]; next } { print > file }' "$WORK/out"
    done
    program ALLOW_LOW_PORTS=yes 'ARGUMENT=a "b" $c 100%' "SCHEDULE=weekly Mon,Thu 03:00"
    print | awk -v dir="$WORK" '/^### /{ n = split($2, p, "/"); file = dir "/" p[n]; next } { print > file }'
    # Only complaints about these files count, not those about other units of this host. A user or a Docker engine that
    # is missing here is no mistake of the unit.
    out=$(systemd-analyze verify "$WORK"/*.service "$WORK"/*.timer 2>&1 | grep -F "$WORK" | grep -v 'not found\|is not executable' || true)
    [ -z "$out" ] || die "$out"
}

run_tests "$@"
