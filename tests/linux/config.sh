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
    for option in --restart=always -d -itd -lservice-deployment-toolkit.service=other --label-file=x; do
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
