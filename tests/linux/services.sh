#!/usr/bin/env bash
# Installs, updates, breaks and removes real services. Needs root, systemd and Docker, and leaves nothing behind.
# Run it on a machine for tests, such as a CI runner, or in a container with tests/linux/run-in-docker.sh.
#   sudo tests/linux/services.sh [filter]    for example test_docker_
# The groups program, update, job, docker, compose, production and by_hand do not depend on each other and can run at the same time. The group
# engine restarts Docker, so it runs alone.
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

ROOT=/opt/ptk-tests
[ "$(id -u)" -eq 0 ] || { echo "This needs root." >&2; exit 2; }

# app <name> <line...>: a folder with service.conf; prints its path
app() {
    local dir="$ROOT/$1"
    mkdir -p "$dir"
    chmod 755 "$ROOT" "$dir"
    printf '%s\n' "NAME=$1" "${@:2}" > "$dir/service.conf"
    echo "$dir"
}

# script <file>: an executable shell script from stdin
script() {
    { echo '#!/bin/sh'; cat; } > "$1"
    chmod 755 "$1"
}

install_app() { "$INSTALL" --config "$ROOT/$1/service.conf"; }

remove_app() {
    [ ! -f "$ROOT/$1/service.conf" ] || "$UNINSTALL" --name "$1" > /dev/null 2>&1 || true
    ! id "$1" > /dev/null 2>&1 || userdel "$1" 2> /dev/null || true
    rm -rf "${ROOT:?}/$1" "/var/lib/$1"
}

active() { systemctl is-active --quiet "$1"; }
log() { journalctl -u "$1" --no-pager -o cat; }
log_has() { grep -qF -- "$2" <<< "$(log "$1")"; }

# example <folder> <name>: a copy of an example under another path, so that the repository stays clean
example() {
    mkdir -p "$ROOT"
    chmod 755 "$ROOT"
    cp -R "$REPO/examples/$1" "$ROOT/$2"
    chmod -R go-w "$ROOT/$2"
    chmod -R a+rX "$ROOT/$2"
}

test_program_example_works_and_keeps_its_data() {
    trap 'remove_app example-program' EXIT
    example program example-program
    expect "example-program is running" install_app example-program
    expect "Hello from a service" curl -fsS http://127.0.0.1:18080/
    expect "enabled" systemctl is-enabled example-program
    [ "$(stat -c %U "/proc/$(systemctl show -p MainPID --value example-program)")" == example-program ] || die "wrong account"
    systemctl restart example-program
    wait_for 10 curl -fsS http://127.0.0.1:18080/
    [ "$(cat "$ROOT/example-program/data/visits.txt")" -ge 3 ] || die "the counter started again"
    wait_for 5 log_has example-program "Stopped cleanly"
    expect "was removed" "$UNINSTALL" --config "$ROOT/example-program/service.conf"
    [ -f "$ROOT/example-program/data/visits.txt" ] || die "the data is gone"
    [ ! -e /etc/systemd/system/example-program.service ] || die "the unit is still there"
}

test_program_receives_arguments_and_variables_unchanged() {
    trap 'remove_app ptk-args' EXIT
    local dir
    dir=$(app ptk-args TYPE=program COMMAND=./app 'ARGUMENT=a "b" $HOME ${X} 100% \n '"'c'" 'ARGUMENT=' 'ENV=TEXT=50% "x" $y \z' ENV_FILE=./secrets.env)
    printf 'SECRET=from the file\n' > "$dir/secrets.env"
    chmod 600 "$dir/secrets.env"
    script "$dir/app" << 'EOT'
printf 'arg=[%s]\n' "$@"
echo "env=[$TEXT] [$SECRET] state=$STATE_DIRECTORY"
exec sleep 1000
EOT
    install_app ptk-args > /dev/null
    wait_for 5 log_has ptk-args 'arg=[a "b" $HOME ${X} 100% \n '"'c']"
    wait_for 5 log_has ptk-args 'env=[50% "x" $y \z] [from the file] state=/var/lib/ptk-args'
}

test_program_cannot_change_itself() {
    trap 'remove_app ptk-write' EXIT
    local dir
    dir=$(app ptk-write TYPE=program COMMAND=./app WRITABLE_PATH=./data)
    script "$dir/app" << 'EOT'
if echo x 2> /dev/null > app; then echo "program: writable"; else echo "program: protected"; fi
if echo x > data/file; then echo "data: writable"; fi
if echo x > "$STATE_DIRECTORY/file"; then echo "state: writable"; fi
exec sleep 1000
EOT
    install_app ptk-write > /dev/null
    wait_for 5 log_has ptk-write "state: writable"
    log_has ptk-write "program: protected" || die "$(log ptk-write)"
    log_has ptk-write "data: writable" || die "$(log ptk-write)"
}

# systemd rates the rights of a service from 0 (none) to 10 (all). Without the sandbox it is more than 9.
test_program_sandbox_leaves_few_rights() {
    trap 'remove_app ptk-sandbox' EXIT
    local dir score
    dir=$(app ptk-sandbox TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app ptk-sandbox > /dev/null
    [ "$(stat -c %U "/proc/$(systemctl show -p MainPID --value ptk-sandbox)")" == ptk-sandbox ] || die "it does not run as its own account"
    score=$(systemd-analyze security ptk-sandbox --no-pager | sed -n 's/.*exposure level for .*: \([0-9.]*\) .*/\1/p')
    [[ "$score" =~ ^[0-2]\. ]] || die "systemd rates the service with $score"
}

test_program_low_port_without_root() {
    trap 'remove_app ptk-port' EXIT
    app ptk-port TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=--bind ARGUMENT=127.0.0.1 ARGUMENT=81 \
        ALLOW_LOW_PORTS=yes HEALTH_URL=http://127.0.0.1:81/ > /dev/null
    expect "ptk-port is running" install_app ptk-port
}

# The variables of a company network must not lead the health check away from this server.
test_program_health_check_does_not_use_a_proxy() {
    trap 'remove_app ptk-proxy' EXIT
    app ptk-proxy TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=--bind ARGUMENT=127.0.0.1 ARGUMENT=18093 \
        HEALTH_URL=http://127.0.0.1:18093/ HEALTH_TIMEOUT=10 > /dev/null
    unset no_proxy NO_PROXY # they would hide a mistake
    export http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9
    expect "ptk-proxy is running" install_app ptk-proxy
}

test_program_crash_is_restarted_but_exit_78_is_not() {
    trap 'remove_app ptk-crash' EXIT
    local dir pid
    dir=$(app ptk-crash TYPE=program COMMAND=./app RESTART_DELAY=1 WRITABLE_PATH=./data)
    script "$dir/app" << 'EOT'
[ ! -e data/stop ] || exit 78
exec sleep 1000
EOT
    install_app ptk-crash > /dev/null
    pid=$(systemctl show -p MainPID --value ptk-crash)
    kill -9 "$pid"
    sleep 2
    wait_for 5 active ptk-crash
    [ "$(systemctl show -p MainPID --value ptk-crash)" != "$pid" ] || die "still the same process"
    touch "$dir/data/stop"
    kill -9 "$(systemctl show -p MainPID --value ptk-crash)"
    sleep 4
    [ "$(systemctl show -p ActiveState --value ptk-crash)" == failed ] || die "exit code 78 was restarted"
}

test_update_that_fails_puts_the_old_version_back() {
    trap 'remove_app ptk-rollback' EXIT
    local dir
    dir=$(app ptk-rollback TYPE=program COMMAND=./app ARGUMENT=1)
    script "$dir/app" << 'EOT'
echo "version $1"
[ "$1" = 1 ] || exit 3
exec sleep 1000
EOT
    install_app ptk-rollback > /dev/null
    sed -i 's/ARGUMENT=1/ARGUMENT=2/' "$dir/service.conf"
    refuse 1 "Putting the previous version back" install_app ptk-rollback
    wait_for 5 active ptk-rollback
    expect '"1"' grep ExecStart /etc/systemd/system/ptk-rollback.service
}

test_update_from_a_pipeline_can_only_choose_the_version() {
    trap 'remove_app ptk-deploy' EXIT
    local dir version
    dir=$(app ptk-deploy TYPE=program COMMAND=./releases/1.0.0/app)
    for version in 1.0.0 1.1.0 1.2.0; do
        mkdir -p "$dir/releases/$version"
        script "$dir/releases/$version/app" <<< "echo version $version; [ $version != 1.2.0 ] || exit 3; exec sleep 1000"
    done
    sed -e "s|^TOOLKIT=.*|TOOLKIT=$REPO|" "$REPO/pipeline/deploy.sh" > "$dir/deploy.sh"
    chmod 755 "$dir/deploy.sh"
    expect "ptk-deploy is running" "$dir/deploy.sh" 1.0.0
    expect "ptk-deploy is running" "$dir/deploy.sh" 1.1.0
    expect "releases/1.1.0/app" grep COMMAND "$dir/service.conf"
    refuse 1 "Putting the previous version back" "$dir/deploy.sh" 1.2.0
    expect "releases/1.1.0/app" grep COMMAND "$dir/service.conf"
    refuse 2 "is not a version" "$dir/deploy.sh" "1.1.0; touch $dir/evil"
    refuse 2 "is not a version" "$dir/deploy.sh" $'1.1.0\nACCOUNT=root'
    refuse 2 "is not a version" "$dir/deploy.sh" ../1.1.0
    refuse 2 "is not a version" "$dir/deploy.sh" --check
    refuse 2 "is not a version" "$dir/deploy.sh"
    [ ! -e "$dir/evil" ] || die "the argument was executed"
    wait_for 5 active ptk-deploy
    log_has ptk-deploy "version 1.1.0" || die "$(log ptk-deploy)"

    # The connection is lost while the installer waits: the new version runs, and the files say so.
    "$dir/deploy.sh" 1.0.0 2>&1 | sed -u '/Writing/q' > /dev/null || true
    expect "releases/1.0.0/app" grep COMMAND "$dir/service.conf"
    expect "releases/1.0.0/app" grep ExecStart /etc/systemd/system/ptk-deploy.service
    # The terminal is closed: the old version runs, and the files say so.
    setsid "$dir/deploy.sh" 1.1.0 > /dev/null 2>&1 &
    wait_for 20 grep -q releases/1.1.0 /etc/systemd/system/ptk-deploy.service
    kill -HUP -- "-$!"
    wait "$!" || true
    expect "releases/1.0.0/app" grep COMMAND "$dir/service.conf"
    expect "releases/1.0.0/app" grep ExecStart /etc/systemd/system/ptk-deploy.service
    wait_for 5 active ptk-deploy

    # Nothing would be replaced, and the old version would be reported as the new one.
    for version in 1.0.0@sha256:0 1.0.0+build '$V'; do
        sed -i "s|^COMMAND=.*|COMMAND=./releases/$version/app|" "$dir/service.conf"
        refuse 2 "has to be a version" "$dir/deploy.sh" 1.1.0
        expect "releases/$version/app" grep COMMAND "$dir/service.conf"
    done
}

# The whole way of somebody who starts: new, check, install, update, audit, uninstall, with a name and never with a path.
test_program_from_new_to_uninstall_by_name() {
    trap '"$UNINSTALL" --name ptk-first > /dev/null 2>&1; userdel ptk-first 2> /dev/null; rm -rf /opt/ptk-first /var/lib/ptk-first' EXIT
    local dir=/opt/ptk-first version
    cd /
    refuse 2 "toolkit.sh new ptk-first" "$TOOLKIT" install ptk-first
    refuse 2 "Say what ptk-first is" "$TOOLKIT" new ptk-first < /dev/null
    [ ! -e "$dir" ] || die "a refused command left a folder"
    expect "toolkit.sh install ptk-first" "$TOOLKIT" new ptk-first --program releases/1.0.0/server.py --port 18095 --data data
    echo "ENV=NOTES=https://example.com/releases/v2" >> "$dir/service.conf"
    [ "$(stat -c %a "$dir/ptk-first.env")" == 600 ] || die "others can read the file for the secrets"
    refuse 2 "exists already" "$TOOLKIT" new ptk-first --program releases/2.0.0/server.py
    refuse 2 "WORKING_FOLDER $dir/releases/1.0.0 does not exist" "$TOOLKIT" check ptk-first
    for version in 1.0.0 v1.1-rc.1 1355; do
        mkdir -p "$dir/releases/$version"
        # It answers with its version. The data stays where it is, whatever the version.
        sed -e "s|{os.environ.get('GREETING', 'Hello')}|$version|" -e 's|"data/visits.txt"|"../../data/visits.txt"|' \
            "$REPO/examples/program/app.py" > "$dir/releases/$version/server.py"
    done
    echo 'raise SystemExit(3)' > "$dir/releases/1355/server.py"
    chmod -R a+rX,go-w "$dir/releases"

    expect "All checks passed for ptk-first" "$TOOLKIT" check ptk-first
    ! systemctl cat ptk-first > /dev/null 2>&1 || die "check has installed it"
    expect "WorkingDirectory=$dir/releases/1.0.0" "$TOOLKIT" show ptk-first
    expect "ptk-first is running" "$TOOLKIT" install ptk-first
    expect "http://127.0.0.1:18095/ answers" "$TOOLKIT" status ptk-first
    expect "./releases/1.0.0" "$TOOLKIT" status
    expect "ptk-first is running" "$TOOLKIT" update ptk-first v1.1-rc.1
    expect "v1.1-rc.1" curl -fsS http://127.0.0.1:18095/
    refuse 1 "Putting the previous version back" "$TOOLKIT" update ptk-first 1355
    expect "WORKING_FOLDER=./releases/v1.1-rc.1" cat "$dir/service.conf"
    expect "NOTES=https://example.com/releases/v2" cat "$dir/service.conf"
    # The installer has started the old version again, and does not wait until it answers.
    wait_for 10 curl -fsS http://127.0.0.1:18095/
    expect "v1.1-rc.1" curl -fsS http://127.0.0.1:18095/
    refuse 2 "releases/9.9.9 does not exist" "$TOOLKIT" update ptk-first 9.9.9
    refuse 2 "is not a version" "$TOOLKIT" update ptk-first latest
    refuse 2 "Which version?" "$TOOLKIT" update ptk-first
    expect "WORKING_FOLDER=./releases/v1.1-rc.1" cat "$dir/service.conf"

    expect "installed  ./releases/v1.1-rc.1  by " "$TOOLKIT" history ptk-first
    expect "ptk-first" "$TOOLKIT" history
    expect "failed, the previous version is back  ./releases/1355  by " "$TOOLKIT" history ptk-first
    ! grep -q 'installed  ./releases/1355' <<< "$("$TOOLKIT" history ptk-first)" || die "a version that never worked is in the history as installed"
    expect "ptk-first is stopped" "$TOOLKIT" stop ptk-first
    refuse 1 "Settings:     $dir/service.conf" "$TOOLKIT" status ptk-first
    expect "ptk-first is running" "$TOOLKIT" start "$dir"
    wait_for 10 curl -fsS http://127.0.0.1:18095/
    # Somebody is editing the file: the service works all the same.
    echo "COMAND=x" >> "$dir/service.conf"
    expect "ptk-first is running" "$TOOLKIT" status ptk-first
    sed -i /COMAND/d "$dir/service.conf"
    expect "Listening on port" "$TOOLKIT" logs ptk-first
    expect "was removed" "$TOOLKIT" uninstall ptk-first
    [ -f "$dir/data/visits.txt" ] || die "the data is gone"
    refuse 2 "ptk-first is not installed" "$TOOLKIT" restart ptk-first
    expect "  removed  ./releases/v1.1-rc.1" "$TOOLKIT" history ptk-first
}

# "python3 server.py" runs every module in this folder, and not only the file that is named.
test_program_working_folder_must_not_be_writable_for_others() {
    trap 'remove_app ptk-folder' EXIT
    local dir
    dir=$(app ptk-folder TYPE=program COMMAND=python3 ARGUMENT=server.py WORKING_FOLDER=./releases/1.0.0)
    mkdir -p "$dir/releases/1.0.0"
    echo > "$dir/releases/1.0.0/module.py"
    chmod 666 "$dir/releases/1.0.0/module.py"
    refuse 2 "releases/1.0.0/module.py" "$INSTALL" --config "$dir/service.conf" --check
    chmod 644 "$dir/releases/1.0.0/module.py"
    # What the program writes itself does not count.
    mkdir "$dir/releases/1.0.0/logs"
    echo WRITABLE_PATH=./releases/1.0.0/logs >> "$dir/service.conf"
    echo > "$dir/releases/1.0.0/logs/today"
    chmod 666 "$dir/releases/1.0.0/logs/today"
    expect "All checks passed" "$INSTALL" --config "$dir/service.conf" --check
    chown nobody "$dir/releases/1.0.0/module.py"
    expect "$dir/releases/1.0.0/module.py" "$INSTALL" --config "$dir/service.conf" --check
}

test_update_changes_the_version_only_where_it_is_one() {
    trap 'remove_app ptk-lines' EXIT
    local dir version updater status=0
    dir=$(app ptk-lines TYPE=program COMMAND=./releases/1.0.0/app ENV_FILE=./releases/1.0.0/app.env ENV=LIBRARY=./releases/1.0.0/lib '# COMMAND=./releases/0.9.0/app' ENV=OTHER=./releases/1.0.0-rc)
    mkdir -p "$dir/releases/1.0.0" "$dir/releases/1.1.0"
    for version in 1.0.0 1.1.0; do
        script "$dir/releases/$version/app" <<< 'exec sleep 1000'
        echo > "$dir/releases/$version/app.env"
    done
    install_app ptk-lines > /dev/null
    expect "service.conf, line 5: releases/1.0.0" "$TOOLKIT" update ptk-lines 1.1.0
    expect ENV_FILE=./releases/1.1.0/app.env cat "$dir/service.conf"
    expect LIBRARY=./releases/1.0.0/lib cat "$dir/service.conf"
    expect 'COMMAND=./releases/0.9.0/app' cat "$dir/service.conf"
    expect OTHER=./releases/1.0.0-rc cat "$dir/service.conf"
    # A text that somebody has given counts everywhere, also in the middle of a word.
    sed -i 's/^ENV=LIBRARY=.*/ENV=APP_VERSION=1.1.0/' "$dir/service.conf"
    expect "ptk-lines is running" "$REPO/linux/update.sh" --config "$dir/service.conf" --before VERSION= --version 1.2.0
    expect ENV=APP_VERSION=1.2.0 cat "$dir/service.conf"

    # Two updates at the same time. The files name the version that runs, whoever wins.
    printf '%s\n' HEALTH_URL=http://127.0.0.1:9/ HEALTH_TIMEOUT=12 >> "$dir/service.conf"
    "$TOOLKIT" update ptk-lines 1.0.0 > "$dir/output" 2>&1 &
    updater=$!
    wait_for 10 grep -q releases/1.0.0/app /etc/systemd/system/ptk-lines.service
    refuse 2 "another deployment runs" "$TOOLKIT" update ptk-lines 1.1.0
    wait "$updater" || status=$?
    [ "$status" -eq 1 ] || die "exit code $status: $(cat "$dir/output")"
    expect COMMAND=./releases/1.1.0/app cat "$dir/service.conf"
    expect releases/1.1.0/app cat /etc/systemd/system/ptk-lines.service
    [ -z "$(ls -d /run/production-toolkit/update.* 2> /dev/null)" ] || die "copies are left"

    # A file is no folder for a version. Refused before anything stops.
    printf '%s\n' NAME=ptk-lines TYPE=program COMMAND=/bin/sleep ARGUMENT=releases/app-1.0.0.jar > "$dir/service.conf"
    refuse 2 "service.conf, line 4" "$TOOLKIT" update ptk-lines 1.1.0
}

# audit <exit code> <name>: prints the report, and fails when it is not complete.
audit() {
    local out status=0
    out=$("$TOOLKIT" audit "$2" 2>&1) || status=$?
    [[ "$status" -eq "$1" && "$out" == *"to look at."* ]] || die "exit code $status: $out"
    echo "$out"
}

test_program_audit_finds_what_is_missing() {
    trap 'remove_app ptk-audit' EXIT
    local dir out
    dir=$(app ptk-audit TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=18096 ENV=DB_PASSWORD=never-print-this \
        ENV=OTHER_PASSWORD_FILE=/run/x HEALTH_URL=http://127.0.0.1:18096/ ENV_FILE=./secrets.env)
    echo A=1 > "$dir/secrets.env"
    chmod 644 "$dir/secrets.env"
    refuse 2 "ptk-audit is not installed" "$TOOLKIT" audit "$dir"
    install_app ptk-audit > /dev/null
    out=$(audit 1 ptk-audit)
    [[ "$out" == *"FIX   These look like secrets"*": DB_PASSWORD"$'\n'* ]] || die "$out"
    [[ "$out" != *never-print-this* ]] || die "it printed a secret"
    [[ "$out" == *"FIX   Other users can read $dir/secrets.env"* ]] || die "$out"
    [[ "$out" == *"FIX   Other computers reach the application directly"* ]] || die "$out"
    [[ "$out" == *"FIX   There is no folder for each version"* ]] || die "$out"
    [[ "$out" == *"ok    http://127.0.0.1:18096/ answers"* ]] || die "$out"
    [[ "$out" == *"ok    What is installed is what service.conf says"* ]] || die "$out"
    # Every finding of the service can be repaired as it says.
    chmod 600 "$dir/secrets.env"
    sed -i -e /DB_PASSWORD/d -e 's/ARGUMENT=18096/ARGUMENT=--bind\nARGUMENT=127.0.0.1\nARGUMENT=18096/' "$dir/service.conf"
    out=$(audit 1 ptk-audit)
    [[ "$out" == *"FIX   service.conf, or the toolkit, has changed"* ]] || die "$out"
    install_app ptk-audit > /dev/null
    out=$(audit 1 ptk-audit)
    [ "$(sed '/^This server/,$d' <<< "$out" | grep -c FIX)" -eq 1 ] || die "$out"
}

test_update_two_at_the_same_time_are_refused() {
    trap 'remove_app ptk-lock' EXIT
    local dir
    dir=$(app ptk-lock TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    # The first one waits for an answer that never comes.
    printf '%s\n' HEALTH_URL=http://127.0.0.1:9/ HEALTH_TIMEOUT=300 >> "$dir/service.conf"
    "$INSTALL" --config "$dir/service.conf" > /dev/null 2>&1 &
    wait_for 10 active ptk-lock
    refuse 2 "Another installation of ptk-lock runs" install_app ptk-lock
    [ "$(stat -c '%U %a' /run/production-toolkit)" == "root 700" ] || die "every user could take the lock"
    refuse 2 "Another installation of ptk-lock runs" "$UNINSTALL" --name ptk-lock
    active ptk-lock || die "the first one was disturbed"
    kill "$!"
    wait "$!" || true
}

test_update_that_is_interrupted_puts_the_old_version_back() {
    trap 'remove_app ptk-break' EXIT
    local dir installer status=0
    dir=$(app ptk-break TYPE=program COMMAND=./app ARGUMENT=1)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app ptk-break > /dev/null
    # Nothing answers there, so the installer waits.
    printf '%s\n' HEALTH_URL=http://127.0.0.1:9/ HEALTH_TIMEOUT=300 >> "$dir/service.conf"
    sed -i 's/ARGUMENT=1/ARGUMENT=2/' "$dir/service.conf"
    "$INSTALL" --config "$dir/service.conf" > "$dir/output" 2>&1 &
    installer=$!
    wait_for 10 grep -q '"2"' /etc/systemd/system/ptk-break.service
    sleep 2
    kill -HUP "$installer"
    wait "$installer" || status=$?
    [ "$status" -eq 1 ] || die "the exit code is $status"
    expect "the installation was interrupted" cat "$dir/output"
    wait_for 5 active ptk-break
    expect '"1"' grep ExecStart /etc/systemd/system/ptk-break.service
}

test_update_leaves_a_foreign_timer_and_account_alone() {
    trap 'remove_app ptk-names; rm -f /etc/systemd/system/ptk-names.timer; systemctl daemon-reload' EXIT
    local dir
    dir=$(app ptk-names TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    printf '[Timer]\nOnCalendar=yearly\nUnit=other.service\n' > /etc/systemd/system/ptk-names.timer
    systemctl daemon-reload
    refuse 2 "A timer named ptk-names already exists" install_app ptk-names
    [ -f /etc/systemd/system/ptk-names.timer ] || die "the timer is gone"
    rm /etc/systemd/system/ptk-names.timer
    systemctl daemon-reload
    useradd --system ptk-names
    refuse 2 "An account named ptk-names already exists" install_app ptk-names
    userdel ptk-names
    install_app ptk-names > /dev/null
    # The account that the toolkit created itself is used again.
    expect "userdel ptk-names" "$UNINSTALL" --name ptk-names
    expect "ptk-names is running" install_app ptk-names
}

test_update_refuses_a_folder_above_that_others_can_change() {
    trap 'rm -rf "$ROOT/shared"; remove_app ptk-above' EXIT
    local dir
    dir=$(app ptk-above TYPE=program COMMAND=../shared/bin/app)
    mkdir -p "$ROOT/shared/bin"
    script "$ROOT/shared/bin/app" <<< 'exec sleep 1000'
    chgrp 65534 "$ROOT/shared"
    chmod 775 "$ROOT/shared"
    refuse 2 "$ROOT/shared" "$INSTALL" --config "$dir/service.conf" --check
    chmod 755 "$ROOT/shared"
    expect "All checks passed" "$INSTALL" --config "$dir/service.conf" --check
}

test_update_first_install_that_fails_leaves_no_service() {
    trap 'remove_app ptk-first' EXIT
    local dir
    dir=$(app ptk-first TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'echo "I am broken"; exit 5'
    refuse 1 "I am broken" install_app ptk-first
    [ ! -e /etc/systemd/system/ptk-first.service ] || die "the unit is still there"
}

test_update_check_that_fails_leaves_the_old_version_running() {
    trap 'chmod 755 $ROOT/ptk-check; remove_app ptk-check' EXIT
    local dir pid
    dir=$(app ptk-check TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app ptk-check > /dev/null
    pid=$(systemctl show -p MainPID --value ptk-check)
    chmod 777 "$dir"
    refuse 2 "Other users can change what this service runs" install_app ptk-check
    chmod 755 "$dir"
    chmod o-x "$dir/app"
    refuse 2 "cannot run $dir/app" install_app ptk-check
    [ "$(systemctl show -p MainPID --value ptk-check)" == "$pid" ] || die "the service was restarted"
}

test_update_check_changes_nothing() {
    local dir
    dir=$(app ptk-dry TYPE=program COMMAND=./app WRITABLE_PATH=./data)
    trap 'rm -rf "$ROOT/ptk-dry"' EXIT
    script "$dir/app" <<< 'exec sleep 1000'
    expect "All checks passed" "$INSTALL" --config "$dir/service.conf" --check
    ! id ptk-dry > /dev/null 2>&1 || die "the account was created"
    [ ! -e "$dir/data" ] && [ ! -e /etc/systemd/system/ptk-dry.service ] || die "something was created"
}

test_update_leaves_a_foreign_service_alone() {
    local dir
    dir=$(app ptk-foreign TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    trap 'rm -rf "$ROOT/ptk-foreign" /etc/systemd/system/ptk-foreign.service; systemctl daemon-reload' EXIT
    printf '[Service]\nExecStart=/bin/sleep 1000\n' > /etc/systemd/system/ptk-foreign.service
    systemctl daemon-reload
    refuse 2 "did not create it" install_app ptk-foreign
    refuse 2 "left alone" "$UNINSTALL" --name ptk-foreign
    [ -f /etc/systemd/system/ptk-foreign.service ] || die "the unit is gone"
}

test_program_native_service_reports_that_it_is_ready() {
    trap 'remove_app ptk-notify' EXIT
    local dir
    dir=$(app ptk-notify TYPE=program COMMAND=python3 ARGUMENT=app.py NATIVE_SERVICE=yes)
    cat > "$dir/app.py" << 'EOT'
import os, socket, time
time.sleep(2)
address = os.environ["NOTIFY_SOCKET"]
with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s:
    s.sendto(b"READY=1", "\0" + address[1:] if address[0] == "@" else address)
time.sleep(1000)
EOT
    expect "ptk-notify is running" install_app ptk-notify
}

test_job_runs_on_schedule_and_on_demand() {
    trap 'remove_app ptk-job' EXIT
    local dir
    dir=$(app ptk-job TYPE=program COMMAND=./app "SCHEDULE=every 1m" WRITABLE_PATH=./data)
    script "$dir/app" <<< 'date +%s >> data/runs'
    expect "Next run" install_app ptk-job
    [ ! -e "$dir/data/runs" ] || die "it ran at once"
    systemctl start ptk-job
    [ "$(wc -l < "$dir/data/runs")" -eq 1 ] || die "it did not run on demand"
    # The first planned run is one minute after the installation.
    wait_for 70 sh -c "[ \$(wc -l < $dir/data/runs) -ge 2 ]"
}

test_docker_example_works_and_keeps_its_volume() {
    trap 'remove_app example-docker; docker volume rm example-docker-data > /dev/null 2>&1' EXIT
    example docker example-docker
    expect "example-docker is running" install_app example-docker
    expect "Hello from a container" curl -fsS http://127.0.0.1:18081/
    [ "$(docker exec example-docker id -u)" == 101 ] || die "the container runs as root"
    grep -q '^CapEff:[[:space:]]*0*$' <<< "$(docker exec example-docker cat /proc/1/status)" || die "the container has capabilities"
    ! docker exec example-docker touch /etc/nginx/file 2> /dev/null || die "the container can change its own files"
    docker exec example-docker sh -c 'echo kept > /var/cache/nginx/file'
    # The death of the docker command must not leave a container behind that blocks the restart.
    kill -9 "$(systemctl show -p MainPID --value example-docker)"
    sleep 6
    wait_for 20 curl -fsS http://127.0.0.1:18081/
    expect "kept" docker exec example-docker cat /var/cache/nginx/file
    expect "docker volume rm example-docker-data" "$UNINSTALL" --config "$ROOT/example-docker/service.conf"
    ! docker container inspect example-docker > /dev/null 2>&1 || die "the container is still there"
    expect "example-docker-data" docker volume ls
}

# The same way as test_program_from_new_to_uninstall_by_name, for an image.
test_docker_from_new_to_uninstall_by_name() {
    trap '"$UNINSTALL" --name ptk-image > /dev/null 2>&1; docker volume rm ptk-image-data; docker rmi ptk/ptk-image:1.0.0 ptk/ptk-image:1355; rm -rf /opt/ptk-image' EXIT
    local config=/opt/ptk-image/service.conf out version
    for version in 1.0.0 1355; do docker tag nginx/nginx-unprivileged:1.31-alpine "ptk/ptk-image:$version"; done
    expect "Created $config" "$TOOLKIT" new ptk-image --image ptk/ptk-image:1.0.0 --port 18097:8080 --data /data
    expect "ptk-image is running" "$TOOLKIT" install ptk-image
    # The strict settings are all there: nothing of the service is left to repair.
    out=$(audit 1 ptk-image)
    [[ "$(sed '/^This server/,$d' <<< "$out")" != *FIX* && "$out" == *"ok    ptk-image runs as the user 101"* ]] || die "$out"
    echo "# ptk/ptk-image:0.0.1 stays in a comment" >> "$config"
    expect "ptk-image is running" "$TOOLKIT" update ptk-image 1355
    expect "ptk/ptk-image:1355" docker container inspect -f '{{.Config.Image}}' ptk-image
    expect "ptk/ptk-image:0.0.1 stays" cat "$config"
    refuse 2 "could not be downloaded" "$TOOLKIT" update ptk-image 9.9.9
    expect "IMAGE=ptk/ptk-image:1355" cat "$config"
    sed -i 's/^IMAGE=.*/IMAGE=ptk\/ptk-image:${TAG}/' "$config"
    refuse 2 "has to be a version" "$REPO/linux/update.sh" --config "$config" --version 1.0.0
}

test_docker_audit_finds_loose_settings() {
    trap 'remove_app ptk-loose' EXIT
    local out part
    app ptk-loose TYPE=docker IMAGE=nginx:1.31-alpine PORT=18098:80 VOLUME=/var/run/docker.sock:/var/run/docker.sock HEALTH_URL=http://127.0.0.1:18098/ > /dev/null
    install_app ptk-loose > /dev/null
    out=$(audit 1 ptk-loose)
    for part in "runs as root" "has special rights of root" "can change its own files" "all the memory" "as many processes" "can control Docker" \
        "Other computers reach ptk-loose directly, without HTTPS, and Docker goes past the firewall: port 18098"; do
        [[ "$out" == *"$part"* ]] || die "'$part' is missing: $out"
    done
}

test_docker_health_check_of_the_image_decides() {
    trap 'remove_app ptk-health' EXIT
    local dir
    dir=$(app ptk-health TYPE=docker IMAGE=nginx:1.31-alpine "DOCKER_OPTION=--health-cmd=true" DOCKER_OPTION=--health-interval=1s)
    expect "starts as root" install_app ptk-health
    active ptk-health || die "it does not run"
    sed -i 's/--health-cmd=true/--health-cmd=false/' "$dir/service.conf"
    refuse 1 "reports unhealthy" install_app ptk-health
    wait_for 10 active ptk-health
    expect "--health-cmd=true" cat /etc/systemd/system/ptk-health.service
}

test_docker_leaves_a_foreign_container_alone() {
    trap 'docker rm -f ptk-other > /dev/null; remove_app ptk-other' EXIT
    app ptk-other TYPE=docker IMAGE=nginx:1.31-alpine > /dev/null
    docker run -d --name ptk-other nginx:1.31-alpine > /dev/null
    refuse 2 "this toolkit did not create it" install_app ptk-other
    expect true docker inspect -f '{{.State.Running}}' ptk-other
}

test_engine_restart_brings_the_container_back() {
    trap 'remove_app ptk-engine' EXIT
    app ptk-engine TYPE=docker IMAGE=nginx:1.31-alpine PORT=127.0.0.1:18090:80 HEALTH_URL=http://127.0.0.1:18090/ > /dev/null
    install_app ptk-engine > /dev/null
    systemctl restart docker
    wait_for 40 curl -fsS http://127.0.0.1:18090/
}

test_compose_example_works_and_keeps_its_volume() {
    trap 'remove_app example-compose; docker volume rm example-compose_cache-data > /dev/null 2>&1' EXIT
    example compose example-compose
    expect "example-compose is running" install_app example-compose
    expect "nginx" curl -fsS http://127.0.0.1:18082/
    docker exec example-compose-cache-1 redis-cli set key kept > /dev/null
    systemctl restart example-compose
    wait_for 40 curl -fsS http://127.0.0.1:18082/
    expect "kept" docker exec example-compose-cache-1 redis-cli get key
    expect "example-compose_cache-data" "$UNINSTALL" --config "$ROOT/example-compose/service.conf"
    [ -z "$(docker ps -aq --filter label=com.docker.compose.project=example-compose)" ] || die "containers are left"
}

# The file on the disk still holds the mistake, so the service must not depend on it.
test_compose_update_that_fails_brings_the_old_file_back() {
    trap 'remove_app example-compose; docker volume rm example-compose_cache-data > /dev/null 2>&1' EXIT
    example compose example-compose
    local dir="$ROOT/example-compose"
    install_app example-compose > /dev/null
    sed -i 's/18082:8080/18082:9999/' "$dir/compose.yaml"
    echo HEALTH_TIMEOUT=10 >> "$dir/service.conf"
    refuse 1 "Putting the previous version back" install_app example-compose
    wait_for 40 curl -fsS http://127.0.0.1:18082/
    systemctl restart example-compose
    wait_for 40 curl -fsS http://127.0.0.1:18082/
    [ "$(stat -c '%U %a' /etc/production-toolkit/example-compose.yaml)" == "root 600" ] || die "others can read the installed file"
    "$UNINSTALL" --name example-compose > /dev/null
    [ ! -e /etc/production-toolkit/example-compose.yaml ] || die "the installed file is left"
}

test_compose_stop_during_the_start_does_not_block_the_next() {
    trap 'remove_app ptk-early; docker rm -f ptk-early-a-1' EXIT
    local dir name delay
    dir=$(app ptk-early TYPE=compose RESTART_DELAY=2 HEALTH_TIMEOUT=180)
    echo services: > "$dir/compose.yaml"
    for name in a b c d; do printf '%s\n' "  $name:" '    image: redis:8.12-alpine' >> "$dir/compose.yaml"; done
    install_app ptk-early > /dev/null
    # Nobody knows at which moment it is creating them, so several are tried.
    for delay in 0.3 0.5 0.8 1.2; do
        systemctl restart ptk-early
        sleep "$delay"
        expect "ptk-early is running" install_app ptk-early
        for name in a b c d; do wait_for 90 docker exec "ptk-early-$name-1" true; done
    done

    # The same for sure: a container that has the name, and goes away while the new version starts.
    systemctl stop ptk-early
    docker create --name ptk-early-a-1 redis:8.12-alpine > /dev/null
    (sleep 8 && docker rm ptk-early-a-1 > /dev/null) &
    expect "ptk-early is running" install_app ptk-early
    wait
    wait_for 60 docker exec ptk-early-a-1 true

    # One that stays belongs to somebody else. The installer does not touch it, and says what is wrong.
    systemctl stop ptk-early
    docker create --name ptk-early-a-1 redis:8.12-alpine > /dev/null
    refuse 1 'The container name "/ptk-early-a-1" is already in use' install_app ptk-early
    expect redis docker container inspect -f '{{.Config.Image}}' ptk-early-a-1
}

# Compose is "active" long before a container runs. Without HEALTH_URL, a failure in this time was reported as success.
test_compose_that_needs_long_for_its_first_container() {
    trap 'remove_app ptk-slow' EXIT
    local dir
    dir=$(app ptk-slow TYPE=compose HEALTH_TIMEOUT=60)
    slow() { printf '%s\n' services: '  a:' '    build:' '      dockerfile_inline: |' '        FROM redis:8.12-alpine' "        RUN $1" > "$dir/compose.yaml"; }
    slow "sleep 8; false"
    refuse 1 "The service was removed again" install_app ptk-slow
    # But one that only needs longer than the installer waits has always been accepted.
    slow "sleep 20"
    sed -i 's/^HEALTH_TIMEOUT=.*/HEALTH_TIMEOUT=6/' "$dir/service.conf"
    expect "still starting after 6 seconds" install_app ptk-slow
    wait_for 90 docker exec ptk-slow-a-1 true
}

test_compose_update_asks_which_image() {
    trap 'remove_app ptk-images; docker rmi me/nginx:1.0.0 nginx:1.0.0 nginx:2.0.0' EXIT
    local dir
    dir=$(app ptk-images TYPE=compose)
    docker tag nginx/nginx-unprivileged:1.31-alpine me/nginx:1.0.0
    docker tag nginx/nginx-unprivileged:1.31-alpine nginx:1.0.0
    docker tag nginx/nginx-unprivileged:1.31-alpine nginx:2.0.0
    printf '%s\n' services: '  a:' '    image: "me/nginx:1.0.0"' '  b:' '    image: nginx:1.0.0 # and not nginx' > "$dir/compose.yaml"
    # A service with the name of the image is no place for a version. Windows line ends stay.
    printf '%s\r\n' '  nginx:' '    image: redis:8.12-alpine' >> "$dir/compose.yaml"
    install_app ptk-images > /dev/null
    refuse 2 "--image me/nginx" "$TOOLKIT" update ptk-images 2.0.0
    expect "ptk-images is running" "$TOOLKIT" update ptk-images 2.0.0 --image nginx
    # nginx: is also the end of me/nginx:, which is another image.
    expect '"me/nginx:1.0.0"' cat "$dir/compose.yaml"
    expect 'image: nginx:2.0.0 # and not nginx' cat "$dir/compose.yaml"
    expect "me/nginx:1.0.0, nginx:2.0.0, redis:8.12-alpine" "$TOOLKIT" status ptk-images
    [ "$(grep -c $'\r' "$dir/compose.yaml")" -eq 2 ] || die "the line ends have changed"
    local out
    # Without HEALTH_URL, the installer does not know whether the containers are up already.
    wait_for 60 docker exec ptk-images-a-1 true
    out=$(audit 1 ptk-images)
    [[ "$out" == *"ptk-images-a-1 can start as many processes"* && "$out" == *"pids_limit: 500"* ]] || die "$out"
    echo "# changed" >> "$dir/compose.yaml"
    out=$(audit 1 ptk-images)
    [[ "$out" == *"FIX   service.conf, or the toolkit, has changed"* ]] || die "$out"
}

# Every step of docs/production/docker.md that does not need the internet.
test_production_example_survives_the_loss_of_its_data() {
    trap 'remove_app example-production-offsite; remove_app example-production-backup; remove_app example-production
        docker volume rm example-production_database ptk-restic > /dev/null 2>&1' EXIT
    example production example-production
    local dir="$ROOT/example-production" db=example-production-db-1 dump
    expect "admin_password created" "$dir/create-secrets.sh"
    expect "admin_password exists and is kept" "$dir/create-secrets.sh"
    expect "example-production is running" install_app example-production
    expect '"username":"admin"' curl -fsS -u "admin:$(cat "$dir/secrets/admin_password")" http://127.0.0.1:18083/v1/me
    [ -z "$(docker port "$db")" ] || die "the database can be reached from outside"
    ! grep -qF "$(cat "$dir/secrets/database_password")" <<< "$(docker inspect example-production-app-1 "$db")" || die "docker inspect shows a password"
    local container user
    for container in "$db" example-production-app-1; do
        user=$(stat -c %u "/proc/$(docker inspect -f '{{.State.Pid}}' "$container")")
        [ "$user" -gt 0 ] || die "$container runs as root"
        expect 'true [ALL] [] [no-new-privileges:true]' docker inspect \
            -f '{{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.CapAdd}} {{.HostConfig.SecurityOpt}}' "$container"
    done
    docker exec "$db" psql -qU app -c "CREATE TABLE marker AS SELECT 'kept' AS text"

    "$INSTALL" --config "$dir/backup/service.conf" > /dev/null
    systemctl start example-production-backup || die "$(log example-production-backup)"
    dump=$(find "$dir/backup/dumps" -name '*.dump')
    [ -s "$dump" ] || die "there is no dump"
    [ "$(stat -c %a "$dump")" == 600 ] || die "others can read the dump"

    printf '%s\n' RESTIC_PASSWORD=test RESTIC_REPOSITORY=/repo > "$dir/offsite/restic.env"
    chmod 600 "$dir/offsite/restic.env"
    echo VOLUME=ptk-restic:/repo >> "$dir/offsite/service.conf"
    "$INSTALL" --config "$dir/offsite/service.conf" > /dev/null
    systemctl start example-production-offsite || die "$(log example-production-offsite)"
    log_has example-production-offsite "no errors were found" || die "$(log example-production-offsite)"

    # The disk is lost: only the copy in the other place is left.
    "$UNINSTALL" --name example-production > /dev/null
    docker volume rm example-production_database > /dev/null
    rm "$dump"
    docker run --rm --env-file "$dir/offsite/restic.env" -v ptk-restic:/repo -v "$dir/restored:/restored" restic/restic:0.20.0 \
        restore latest --target /restored > /dev/null
    install_app example-production > /dev/null
    docker stop example-production-app-1 > /dev/null
    docker exec -i "$db" pg_restore -U app -d app --clean --if-exists --single-transaction < "$(find "$dir/restored" -name '*.dump')"
    systemctl restart example-production
    wait_for 60 curl -fsS http://127.0.0.1:18083/healthcheck
    expect kept docker exec "$db" psql -tU app -c "SELECT text FROM marker"
}

test_production_files_backup_example_restores() {
    trap 'remove_app program; remove_app example-files-backup; rm -rf /usr/local/bin/restic "$ROOT/repo" "$ROOT/restored"' EXIT
    example program program
    example files-backup example-files-backup
    docker create --name ptk-restic restic/restic:0.20.0 > /dev/null
    docker cp ptk-restic:/usr/bin/restic /usr/local/bin/restic 2> /dev/null
    docker rm ptk-restic > /dev/null
    mkdir "$ROOT/program/data" "$ROOT/repo"
    echo 42 > "$ROOT/program/data/visits.txt"
    chmod 600 "$ROOT/program/data/visits.txt"
    # The job may only write to its own folders, so the test gives it one more. A real copy goes over the network.
    printf '%s\n' RESTIC_PASSWORD=test "RESTIC_REPOSITORY=$ROOT/repo" > "$ROOT/example-files-backup/restic.env"
    chmod 600 "$ROOT/example-files-backup/restic.env"
    echo "WRITABLE_PATH=$ROOT/repo" >> "$ROOT/example-files-backup/service.conf"
    expect "Next run" install_app example-files-backup
    systemctl start example-files-backup || die "$(log example-files-backup)"
    log_has example-files-backup "no errors were found" || die "$(log example-files-backup)"
    env RESTIC_PASSWORD=test restic --no-cache -r "$ROOT/repo" restore latest --target "$ROOT/restored" > /dev/null
    expect 42 find "$ROOT/restored" -name visits.txt -exec cat {} +
}

test_job_example_writes_a_backup() {
    trap 'remove_app example-job; docker volume rm example-docker-data > /dev/null 2>&1' EXIT
    example job example-job
    docker volume create example-docker-data > /dev/null
    docker run --rm -v example-docker-data:/data alpine:3.25 sh -c 'echo content > /data/file'
    expect "Next run" install_app example-job
    systemctl start example-job
    expect "./file" tar -tzf "$ROOT/example-job/backups/data-$(date -u +%Y-%m-%d).tar.gz"
    ! docker container inspect example-job > /dev/null 2>&1 || die "the container is still there"
}

test_job_that_hangs_is_stopped() {
    trap 'remove_app ptk-hang' EXIT
    app ptk-hang TYPE=docker IMAGE=alpine:3.25 "SCHEDULE=daily 03:00" JOB_TIMEOUT=1 STOP_TIMEOUT=1 ARGUMENT=sleep ARGUMENT=1000 > /dev/null
    install_app ptk-hang > /dev/null
    # One minute is the shortest limit. A drop-in shortens it for the test.
    mkdir -p /etc/systemd/system/ptk-hang.service.d
    printf '[Service]\nTimeoutStartSec=5\n' > /etc/systemd/system/ptk-hang.service.d/test.conf
    systemctl daemon-reload
    ! systemctl start ptk-hang 2> /dev/null || die "the job did not run into its limit"
    rm -r /etc/systemd/system/ptk-hang.service.d
    ! docker container inspect ptk-hang > /dev/null 2>&1 || die "the container runs on"
}

run_tests "$@"
