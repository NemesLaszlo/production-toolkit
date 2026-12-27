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

# as_foreigner <command...>: as an ordinary user of the server, who has nothing to do with the application
as_foreigner() { setpriv --reuid=65534 --regid=65534 --clear-groups "$@"; }
foreign_can_read() { as_foreigner cat "$1" > /dev/null 2>&1; }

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
    trap 'set +e; "$UNINSTALL" --name ptk-first > /dev/null 2>&1; userdel ptk-between 2> /dev/null; userdel ptk-first 2> /dev/null; rm -rf /opt/ptk-first /var/lib/ptk-first "$ROOT/ptk-second"' EXIT
    local dir=/opt/ptk-first version out command number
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

    # Whoever has a strict umask starts with folders that only root can open. The installation lets the account in, but not below.
    chmod 750 "$dir" "$dir/releases"
    refuse 2 "Run: sudo chmod o+rx \"$dir/releases\"" "$TOOLKIT" check ptk-first
    chmod 755 "$dir/releases"
    expect "All checks passed for ptk-first" "$TOOLKIT" check ptk-first
    chmod 755 "$dir"
    expect "All checks passed for ptk-first" "$TOOLKIT" check ptk-first
    [ "$(stat -c '%U %G %a' "$dir")" == "root root 755" ] || die "check has closed the folder"
    ! systemctl cat ptk-first > /dev/null 2>&1 || die "check has installed it"
    expect "WorkingDirectory=$dir/releases/1.0.0" "$TOOLKIT" show ptk-first
    expect "Closing $dir: only root and the account ptk-first can open it now" "$TOOLKIT" install ptk-first
    [ "$(stat -c '%U %G %a' "$dir")" == "root ptk-first 750" ] || die "$(stat -c '%U %G %a' "$dir")"
    ! foreign_can_read "$dir/releases/1.0.0/server.py" || die "another user can read the program"
    # A new version is behind the same door, whatever its own rights are.
    ! foreign_can_read "$dir/releases/v1.1-rc.1/server.py" || die "another user can read the next version"
    expect "http://127.0.0.1:18095/ answers" "$TOOLKIT" status ptk-first
    # Whoever forgets sudo must not read that the file is gone.
    refuse 2 "Health:       only root can read the settings. Run it with sudo" as_foreigner "$TOOLKIT" status ptk-first
    for command in show check install audit update; do
        refuse 2 "Only root can open $dir. Run it with sudo." as_foreigner "$TOOLKIT" "$command" ptk-first v1.1-rc.1
    done
    refuse 2 "Only root can open $dir. Run it with sudo." as_foreigner "$INSTALL" --config "$dir/service.conf" --print
    # A second service in the folder that is closed now. It has to learn that before systemd does.
    printf '%s\n' NAME=ptk-second TYPE=program COMMAND=/bin/sleep > "$dir/second.conf"
    refuse 2 "or let it run with the account that can open this one: ACCOUNT=ptk-first" "$INSTALL" --config "$dir/second.conf" --check
    echo ACCOUNT=ptk-first >> "$dir/second.conf"
    expect "All checks passed" "$INSTALL" --config "$dir/second.conf" --check
    # The same for a service in a folder of its own that starts in this one
    printf '%s\n' NAME=ptk-second TYPE=program COMMAND=/bin/sleep WORKING_FOLDER="$dir/releases/1.0.0" > "$(app ptk-second)/service.conf"
    refuse 2 "or let it run with the account that can open this one: ACCOUNT=ptk-first" "$INSTALL" --config "$ROOT/ptk-second/service.conf" --check
    out=$("$TOOLKIT" audit ptk-first 2>&1) || true
    [[ "$out" == *"ok    Only root and the account ptk-first can read the program"* ]] || die "$out"
    useradd --system --user-group --groups ptk-first ptk-between
    out=$("$TOOLKIT" audit ptk-first 2>&1) || true
    [[ "$out" == *"but also others in the group ptk-first: ptk-between"* ]] || die "$out"
    # Another account for the service that is installed: the folder is its own, and only has to change hands.
    rm "$dir/second.conf"
    echo ACCOUNT=ptk-between >> "$dir/service.conf"
    gpasswd -d ptk-between ptk-first > /dev/null
    refuse 2 "run: sudo chgrp ptk-between \"$dir\"" "$TOOLKIT" check ptk-first
    sed -i /ACCOUNT=/d "$dir/service.conf"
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
    out=$("$TOOLKIT" uninstall ptk-first)
    [[ "$out" == *"was removed"* && "$out" == *"sudo chgrp root \"$dir\""* ]] || die "$out"
    [ -f "$dir/data/visits.txt" ] || die "the data is gone"
    refuse 2 "ptk-first is not installed" "$TOOLKIT" restart ptk-first
    expect "  removed  ./releases/v1.1-rc.1" "$TOOLKIT" history ptk-first
    refuse 2 "Only root can open $dir. Run it with sudo." as_foreigner "$TOOLKIT" show ptk-first
    # The account was deleted, as uninstall says, and the folder is still closed for its number. It can be installed again, and gets another number.
    userdel ptk-first
    # Open for a group that exists: it stays as it is, and nobody is told to open it for everybody.
    chgrp ptk-between "$dir"
    refuse 2 "The group ptk-between can open $dir" "$TOOLKIT" check ptk-first
    # A group that no account has, because some systems give the number that is free to the next account.
    number=54321
    chgrp "$number" "$dir"
    expect "ptk-first is running" "$TOOLKIT" install ptk-first
    [ "$(id -g ptk-first)" -ne "$number" ] || die "the new account has the old number, so this proves nothing"
    [ "$(stat -c '%U %G %a' "$dir")" == "root ptk-first 750" ] || die "$(stat -c '%U %G %a' "$dir")"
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
    # Not root:root, which would take a closed folder away from the account.
    expect "sudo chown root <path>" "$INSTALL" --config "$dir/service.conf" --check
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

# A service that was installed before the toolkit closed folders: it stays as it is, and audit says what to do.
test_program_folder_that_is_open_stays_open_until_somebody_closes_it() {
    trap 'remove_app ptk-open; rm -f /etc/nginx/ptk-open.conf /etc/nginx/ptk-open2.conf "$ROOT/ptk-link"
        rm -rf /usr/lib/systemd/system/ptk-reader.service /etc/systemd/system/ptk-reader.service.d; systemctl daemon-reload' EXIT
    local dir out command
    dir=$(app ptk-open TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=--bind ARGUMENT=127.0.0.1 ARGUMENT=18097 \
        WORKING_FOLDER=./releases/1.0.0 HEALTH_URL=http://127.0.0.1:18097/)
    mkdir -p "$dir/releases/1.0.0" /etc/nginx
    echo "a page" > "$dir/releases/1.0.0/index.html"
    # A web server that reads files in there would lose them, also when it knows the folder by a link. So the first installation says it, and
    # leaves the folder open.
    ln -s "$dir" "$ROOT/ptk-link"
    echo "root $ROOT/ptk-link;" > /etc/nginx/ptk-open.conf
    echo "root ${dir}2;" > /etc/nginx/ptk-open2.conf # another application, which must not count
    out=$(install_app ptk-open)
    [[ "$out" == *"NOTE: every user of this server can still read $dir"*/etc/nginx/ptk-open.conf* ]] || die "$out"
    foreign_can_read "$dir/releases/1.0.0/index.html" || die "it was closed all the same"
    out=$(audit 1 ptk-open)
    [[ "$out" == *"FIX   Every user of this server can read the program in $dir/releases/1.0.0"*"/etc/nginx/ptk-open.conf"* ]] || die "$out"
    # Without the web server, an update still changes no rights: something else can count on them.
    rm /etc/nginx/ptk-open.conf
    out=$(install_app ptk-open)
    [[ "$out" != *Closing* ]] || die "an update has closed the folder: $out"
    foreign_can_read "$dir/releases/1.0.0/index.html" || die "an update has closed the folder without a word"
    # A version that only root can open: the hint lets the account in, and nobody else.
    chmod 750 "$dir/releases/1.0.0"
    refuse 2 "The account ptk-open cannot open $dir/releases/1.0.0" "$TOOLKIT" check ptk-open
    command=$("$TOOLKIT" check ptk-open 2>&1 | sed -n 's/^ *Run: sudo \(chgrp .*\) && sudo \(chmod .*\)/\1 \&\& \2/p' || true)
    [ "$command" == "chgrp -R ptk-open \"$dir/releases/1.0.0\" && chmod -R g+rX \"$dir/releases/1.0.0\"" ] || die "the hint is: $command"
    eval "$command"
    "$TOOLKIT" check ptk-open > /dev/null || die "the hint does not help"
    ! foreign_can_read "$dir/releases/1.0.0/index.html" || die "the hint opens the version for everybody"
    chmod 755 "$dir/releases/1.0.0"
    # The service of a package, with another account
    printf '%s\n' '[Service]' "ExecStart=/bin/cat \"$dir/releases/1.0.0/index.html\"" > /usr/lib/systemd/system/ptk-reader.service
    mkdir -p /etc/systemd/system/ptk-reader.service.d
    printf '%s\n' '[Service]' 'User = daemon' > /etc/systemd/system/ptk-reader.service.d/user.conf
    systemctl daemon-reload
    out=$(audit 1 ptk-open)
    [[ "$out" == *"/usr/lib/systemd/system/ptk-reader.service"* && "$out" != *"sudo chgrp"* ]] || die "$out"
    # The other way round: the account is in the first file, and the path in the one that was added
    printf '%s\n' '[Service]' DynamicUser=yes ExecStart=/bin/true > /usr/lib/systemd/system/ptk-reader.service
    printf '%s\n' '[Service]' "ReadOnlyPaths=$dir" > /etc/systemd/system/ptk-reader.service.d/user.conf
    systemctl daemon-reload
    out=$(audit 1 ptk-open)
    [[ "$out" == *"/etc/systemd/system/ptk-reader.service.d/user.conf"* ]] || die "$out"
    rm -r /usr/lib/systemd/system/ptk-reader.service /etc/systemd/system/ptk-reader.service.d
    systemctl daemon-reload
    # What it prints closes the gap, and the application goes on.
    out=$(audit 1 ptk-open)
    command=$(sed -n 's/^ *Run: sudo \(chgrp .*\)/\1/p' <<< "$out")
    [ -n "$command" ] || die "$out"
    eval "${command//sudo /}"
    ! foreign_can_read "$dir/releases/1.0.0/index.html" || die "it is still open after: $command"
    out=$("$TOOLKIT" audit ptk-open 2>&1) || true
    [[ "$out" == *"ok    Only root and the account ptk-open can read the program"* ]] || die "$out"
    systemctl restart ptk-open
    wait_for 10 curl -fsS http://127.0.0.1:18097/
    expect "ptk-open is running" install_app ptk-open
}

# job <name> <line...>: a program that is quick to install, because nothing has to run
job() { app "$1" TYPE=program COMMAND=/bin/true "SCHEDULE=daily 03:00" "${@:2}"; }

# Where closing the folder would take something away, or change nothing, the installer leaves it open and says why. The audit says the same, and
# gives the command only when it is right.
test_program_folder_that_the_installer_does_not_close() {
    trap 'set +e; umount "$ROOT/ptk-readonly"; for dir in chosen folder owner far readonly; do remove_app "ptk-$dir"; done
        "$UNINSTALL" --name ptk-named > /dev/null; userdel ptk-named; rm -rf "$ROOT/ptk-elsewhere" "$ROOT/ptk-bin"' EXIT
    local dir out
    dir=$(job ptk-chosen ACCOUNT=nobody)
    out=$(install_app ptk-chosen)
    [[ "$out" == *"NOTE: every user of this server can still read $dir"*"service.conf names ACCOUNT=nobody"* ]] || die "$out"
    out=$(audit 1 ptk-chosen)
    [[ "$out" == *"FIX   Every user of this server can read"*"When nothing else needs $dir, run: sudo chgrp $(id -gn nobody) \"$dir\" && sudo chmod 750"* ]] || die "$out"
    # A program that runs as nobody is no reason to call the folder open for ever.
    chgrp "$(id -gn nobody)" "$dir"
    chmod 750 "$dir"
    out=$(audit 1 ptk-chosen)
    [[ "$out" != *"FIX   Every user"* ]] || die "$out"
    # On Debian, other accounts are in the group of nobody.
    [[ "$out" == *"ok    Only root and the account nobody can read the program"* ||
        "$out" == *"LOOK  Not only root and the account nobody can read the program, but also others in the group nogroup: "* ]] || die "$out"
    # No answer is no good answer.
    mkdir "$ROOT/ptk-bin"
    script "$ROOT/ptk-bin/setpriv" <<< 'exit 1'
    out=$(PATH=$ROOT/ptk-bin:$PATH audit 1 ptk-chosen)
    [[ "$out" == *"LOOK  Who can read the program in $dir was not checked"* ]] || die "$out"

    # A folder with another name, such as /opt or /srv/apps
    dir=$(job ptk-folder)
    sed -i s/NAME=ptk-folder/NAME=ptk-named/ "$dir/service.conf"
    expect "$dir is not named ptk-named" install_app ptk-folder
    foreign_can_read "$dir/service.conf" || die "it closed a folder that can belong to others too"
    out=$(audit 1 ptk-named)
    [[ "$out" == *"$dir is not named ptk-named"* && "$out" != *"sudo chgrp"* ]] || die "$out"

    # Another user puts the versions there, and another service is in the folder that is not installed yet.
    dir=$(job ptk-owner)
    mkdir -p "$dir/releases/1.0.0"
    chown daemon "$dir/releases/1.0.0"
    printf '%s\n' NAME=ptk-second TYPE=program COMMAND=/bin/true > "$dir/second.conf"
    expect "$dir/releases/1.0.0 belongs to daemon" install_app ptk-owner
    foreign_can_read "$dir/service.conf" || die "it closed the folder for daemon"
    out=$(audit 1 ptk-owner)
    [[ "$out" == *"$dir/releases/1.0.0 belongs to daemon"* && "$out" != *"sudo chgrp"* ]] || die "$out"
    chown root "$dir/releases/1.0.0"
    "$UNINSTALL" --name ptk-owner > /dev/null
    chgrp daemon "$dir"
    expect "The group daemon can open $dir" install_app ptk-owner
    chgrp root "$dir"
    "$UNINSTALL" --name ptk-owner > /dev/null
    expect "$dir/second.conf" install_app ptk-owner
    foreign_can_read "$dir/service.conf" || die "it closed the folder for the second service"

    # The program is somewhere else, so closing this folder would not help.
    mkdir "$ROOT/ptk-elsewhere"
    dir=$(job ptk-far "WORKING_FOLDER=$ROOT/ptk-elsewhere")
    out=$(install_app ptk-far)
    [[ "$out" == *"can still read $ROOT/ptk-elsewhere"*"The program is not in $dir"* ]] || die "$out"
    out=$(audit 1 ptk-far)
    [[ "$out" == *"The program is not in $dir"* && "$out" != *"sudo chgrp"* ]] || die "$out"
    script "$ROOT/ptk-elsewhere/tool" <<< 'true'
    sed -i -e /WORKING_FOLDER/d -e "s|^COMMAND=.*|COMMAND=$ROOT/ptk-elsewhere/tool|" "$dir/service.conf"
    out=$(audit 1 ptk-far)
    [[ "$out" == *"LOOK  Every user of this server can read $ROOT/ptk-elsewhere/tool, which is not in $dir"* ]] || die "$out"
    # Java or Node.js from an archive is somewhere else, and what it runs is in this folder.
    "$UNINSTALL" --name ptk-far > /dev/null
    chgrp root "$dir"
    expect "Closing $dir: only root" install_app ptk-far
    ! foreign_can_read "$dir/service.conf" || die "everybody can read the program of a runtime"

    # A disk that does not let the rights be changed
    dir=$(job ptk-readonly)
    mount --bind "$dir" "$dir"
    mount -o remount,bind,ro "$dir"
    expect "NOTE: $dir could not be closed" install_app ptk-readonly
}

# The disk of the application can be another one than the disk of the system.
test_program_audit_looks_at_the_disk_of_the_application() {
    trap 'set +e; umount -l "$ROOT/ptk-disk/my data" "$ROOT/ptk-work"; remove_app ptk-disk; rm -rf "$ROOT/ptk-work"' EXIT
    local dir out
    dir=$(job ptk-disk "WRITABLE_PATH=./my data" "WORKING_FOLDER=$ROOT/ptk-work")
    mkdir "$dir/my data" "$ROOT/ptk-work"
    mount -t tmpfs -o size=1m tmpfs "$dir/my data"
    mount -t tmpfs -o size=1m,mode=755 tmpfs "$ROOT/ptk-work"
    install_app ptk-disk > /dev/null
    out=$(audit 1 ptk-disk)
    [[ "$out" == *"ok    The disk of $ROOT/ptk-work is 0 % full"*"ok    The disk of $dir/my data is 0 % full"* ]] || die "$out"
    head -c 900K /dev/zero > "$dir/my data/large"
    out=$(audit 1 ptk-disk)
    [[ "$out" == *"FIX   The disk of $dir/my data is "*"sudo du -xh \"$dir/my data\""* ]] || die "$out"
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
    refuse 2 "cannot open $dir/app" install_app ptk-check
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
    trap 'remove_app ptk-loose; umount /run/ptk-volume' EXIT
    local out part
    mkdir -p /run/ptk-volume
    mount -t tmpfs -o size=1m tmpfs /run/ptk-volume
    app ptk-loose TYPE=docker IMAGE=nginx:1.31-alpine PORT=18098:80 VOLUME=/var/run/docker.sock:/var/run/docker.sock VOLUME=/run/ptk-volume:/x:ro \
        HEALTH_URL=http://127.0.0.1:18098/ > /dev/null
    install_app ptk-loose > /dev/null
    out=$(audit 1 ptk-loose)
    for part in "runs as root" "has special rights of root" "can change its own files" "all the memory" "as many processes" "can control Docker" \
        "The disk of $(docker info -f '{{.DockerRootDir}}') is" "The disk of /run/ptk-volume is" \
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

# The guides in docs/by-hand promise that their commands work, so these tests take them from the page and run them.
sudo() { "$@"; }
# An editor needs a person. A test says in edit() what this person would do.
sudoedit() {
    [ -f "$1" ] || die "$1 does not exist"
    ! declare -F edit > /dev/null || edit "$1"
}
apt-get() { [[ "$*" =~ ^(update|install\ -y\ (restic|nginx|apache2|ufw|unattended-upgrades))$ ]] || die "apt-get $*"; } # restic comes from its image, the others are in the machine

# section <page> <start of the heading> [sed expression...]: runs the bash blocks below this heading, with changes
# Below a line that starts with "Ubuntu and Debian" or "Rocky, AlmaLinux and RHEL", the blocks count for these systems only, until a line
# that starts with **.
section() {
    local page="$REPO/docs/by-hand/$1" heading="$2" code other="Ubuntu and Debian"
    [ ! -e /etc/debian_version ] || other="Rocky, AlmaLinux and RHEL"
    shift 2
    code=$(awk -v heading="## $heading" -v other="$other" '
        /^## / { on = index($0 " ", heading " ") == 1 }
        /^(## |\*\*|Ubuntu and Debian|Rocky, AlmaLinux and RHEL)/ { skip = index($0, other) == 1 }
        /^```/ { if (block) { block = 0; next } block = on && !skip && $0 == "```bash"; next }
        block' "$page")
    [ -n "$code" ] || die "there are no commands below '$heading'"
    [ "$#" -eq 0 ] || code=$(sed -E "${@/#/-e}" <<< "$code")
    RAN+=("$heading")
    eval "$code"
}

# every_section_ran <page>: a new step without a test must not go unnoticed
every_section_ran() {
    local heading
    while read -r heading; do
        [[ " ${RAN[*]} " == *" ${heading%% *} "* ]] || die "nothing has run the commands below: $heading"
    done < <(awk '/^## / { heading = substr($0, 4) } /^```bash/ { print heading }' "$REPO/docs/by-hand/$1" | sort -u)
}

# The guides get the toolkit from GitHub. Here it is this working copy.
git() { [ "$*" == "clone https://github.com/NemesLaszlo/production-toolkit.git /opt/production-toolkit" ] || die "git $*"; }
ln -sfn "$REPO" /opt/production-toolkit
BY_HAND=/opt/production-toolkit/by-hand

# What visitors reach: HTTPS on port 443 with a certificate that curl accepts, port 80 that leads there, and on port 8099 a monitoring that
# writes down who calls. visitors <days that the certificate is good for>
visitors() {
    systemctl stop ptk-visitors 2> /dev/null || true
    mkdir -p /tmp/visitors
    grep -q app.example.com /etc/hosts || echo "127.0.0.1 app.example.com" >> /etc/hosts
    openssl req -x509 -newkey rsa:2048 -nodes -days "$1" -subj /CN=app.example.com -addext subjectAltName=DNS:app.example.com \
        -keyout /tmp/visitors/key.pem -out /tmp/visitors/cert.pem 2> /dev/null
    export CURL_CA_BUNDLE=/tmp/visitors/cert.pem
    cat > /tmp/visitors/server.py << 'EOT'
import http.server, ssl, threading
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        port = self.server.server_port
        if port == 8099: open("/tmp/visitors/calls", "a").write(self.path + "\n")
        self.send_response(301 if port == 80 else 200)
        if port == 80: self.send_header("Location", "https://app.example.com" + self.path)
        self.send_header("Content-Length", "0"); self.end_headers()
servers = [http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler) for port in (80, 8099, 443)]
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/tmp/visitors/cert.pem", "/tmp/visitors/key.pem")
servers[2].socket = context.wrap_socket(servers[2].socket, server_side=True)
for server in servers[:2]: threading.Thread(target=server.serve_forever).start()
servers[2].serve_forever()
EOT
    touch /tmp/visitors/calls
    systemd-run -q --collect --unit ptk-visitors python3 /tmp/visitors/server.py
    wait_for 20 curl -fsS https://app.example.com/
}
calls() { grep -c "$1" /tmp/visitors/calls || true; }
# shellcheck disable=SC2329 # the traps call it
clean_visitors() {
    systemctl stop ptk-visitors
    rm -rf /tmp/visitors /etc/letsencrypt
    hosts=$(grep -v app.example.com /etc/hosts)
    echo "$hosts" > /etc/hosts
}

# The real restic, which is not in the packages of every test machine
restic_from_image() {
    docker create --name ptk-restic-binary restic/restic:0.20.0 > /dev/null
    docker cp -q ptk-restic-binary:/usr/bin/restic /usr/bin/restic
    docker rm ptk-restic-binary > /dev/null
}

# checked <expected exit code> <name>: what production-check.sh prints
checked() {
    local out code=0
    out=$("$BY_HAND/linux/production-check.sh" "$2" https://app.example.com/health 2>&1) || code=$?
    [ "$code" -eq "$1" ] || die "exit code $code instead of $1: $out"
    echo "$out"
}
# has_line <output> <line>...
has_line() {
    local out=$1 line
    shift
    for line in "$@"; do [[ "$out" == *"$line"* ]] || die "'$line' is not in: $out"; done
}
# What is left to fix on a test machine does not come from the application: the clock belongs to the computer around it, and so does the disk.
# only_the_machine <output> [what else may be left]
only_the_machine() {
    local left
    left=$(grep '^  FIX' <<< "$1" | grep -v "The clock is not\\|The disk of\\|${2:-The clock is not}" || true)
    [ -z "$left" ] || die "the page is done, and this is left: $left"
}

test_by_hand_linux() {
    trap 'set +e; systemctl disable --now my-app my-app-backup.timer; rm -rf /etc/systemd/system/my-app* /opt/my-app /etc/my-app-backup /var/lib/my-app /var/lib/my-app-backup /tmp/publish /tmp/restored /mnt/ptk-repository /usr/bin/restic /tmp/other-computer /etc/ssh/sshd_config.d/00-hardening.conf /etc/apt/apt.conf.d/20auto-upgrades; systemctl daemon-reload; systemctl stop "$ssh"; clean_visitors; userdel my-app' EXIT
    ssh=sshd # the trap needs it also after the end of this function
    [ ! -e /etc/debian_version ] || ssh=ssh
    local version RAN=() out line update=("$BY_HAND/linux/update.sh" my-app)
    local address=http://127.0.0.1:8080/health
    # publish <version>: what a person has built and copied to the server
    publish() {
        rm -rf /tmp/publish
        mkdir -p /tmp/publish
        sed "s/VERSION/$1/" > /tmp/publish/server.py << 'EOT'
import http.server, os, sys, time
assert "VERSION" != "9.0.0", "this version is broken"
if "VERSION" == "9.2.0": sys.exit(78)
open(os.environ["DATA_FOLDER"] + "/marker", "a").write("VERSION\n")
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if "VERSION" == "9.1.0": time.sleep(600)
        self.send_response(200); self.end_headers(); self.wfile.write(b"VERSION " + os.environ["SECRET"].encode())
http.server.ThreadingHTTPServer(("127.0.0.1", 8080), Handler).serve_forever()
EOT
    }
    # shellcheck disable=SC2329 # sudoedit calls it
    edit() {
        case "$1" in
            */my-app.env) grep -q SECRET "$1" || echo SECRET=from-the-file >> "$1" ;;
            */my-app-backup.service) sed -i 's|^#\(ExecStartPost=.*\) https://.*|\1 http://127.0.0.1:8099/alive|' "$1" ;;
            */my-app.service) sed -i 's|^ExecStart=.*|ExecStart=/usr/bin/python3 server.py|' "$1" ;;
            */restic.env) printf '%s\n' RESTIC_REPOSITORY=/mnt/ptk-repository RESTIC_PASSWORD=x > "$1" ;;
        esac
    }
    publish 1.0.0
    section linux.md 1
    section linux.md 2
    section linux.md 3
    # Once more, as somebody does who is not sure whether it worked: the password is still there, and still closed.
    section linux.md 2 '/useradd/d'
    section linux.md 3
    [ "$(stat -c '%U %G %a' /opt/my-app)" == "root my-app 750" ] || die "$(stat -c '%U %G %a' /opt/my-app)"
    ! foreign_can_read /opt/my-app/releases/1.0.0/server.py || die "another user can read the program"
    [ "$(cat /opt/my-app/my-app.env)" == SECRET=from-the-file ] || die "the second time has emptied the file with the passwords"
    [ "$(stat -c '%U %a' /opt/my-app/my-app.env)" == "root 600" ] || die "others can read the passwords"
    section linux.md 4
    out=$(systemd-analyze verify /etc/systemd/system/my-app.service 2>&1) || true
    ! grep -q my-app <<< "$out" || die "$out"
    out=$(section linux.md 5 2>&1) || die "$out"
    [[ "$out" == *"It answers."* ]] || die "$out"
    grep -q '127.0.0.1:8080' <<< "$out" || die "the page does not show where it listens: $out"
    RAN+=(5)
    expect "1.0.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    expect enabled systemctl is-enabled my-app
    [ "$(stat -c %U "/proc/$(systemctl show -p MainPID --value my-app)")" == my-app ] || die "wrong account"
    out=$(systemd-analyze security my-app --no-pager | tail -n 1 | grep -oE '[0-9]+\.[0-9]')
    awk -v score="$out" 'BEGIN { exit !(score < 2) }' || die "the page promises less than 2, and it is $out"

    publish 1.1.0
    section linux.md 6
    expect "1.1.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    ! foreign_can_read /opt/my-app/releases/1.1.0/server.py || die "another user can read the new version"
    refuse 2 "runs 1.1.0 already" "${update[@]}" 1.1.0 "$address"
    refuse 2 "There is no folder" "${update[@]}" 7.0.0 "$address"
    refuse 2 "is not a version" "${update[@]}" ../1.0.0 "$address"
    refuse 2 "is not an address" "${update[@]}" 1.0.0 127.0.0.1:8080
    refuse 2 "There is no /etc/systemd/system/other.service" "${update[0]}" other 1.0.0 "$address"
    for version in 9.0.0 9.1.0; do # one that ends at once, and one that accepts a request and never answers
        publish "$version"
        cp -R /tmp/publish "/opt/my-app/releases/$version"
        chmod o+w "/opt/my-app/releases/$version/server.py"
        refuse 2 "Not only root can change" "${update[@]}" "$version" "$address"
        chmod -R u=rwX,go=rX "/opt/my-app/releases/$version"
        refuse 1 "releases/1.1.0 runs again." "${update[@]}" "$version" "$address" 8
        expect "1.1.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    done
    # A wrong setting: started once, and not again every five seconds
    publish 9.2.0
    cp -R /tmp/publish /opt/my-app/releases/9.2.0
    ln -sfn releases/9.2.0 /opt/my-app/current
    systemctl restart my-app || true
    sleep 7
    [ "$(systemctl show -p ActiveState -p NRestarts --value my-app | sort | xargs)" == "0 failed" ] || die "it starts again after the exit code 78"
    ln -sfn releases/1.1.0 /opt/my-app/current
    systemctl restart my-app
    # A lost connection in the middle
    "${update[@]}" 9.1.0 "$address" 60 > /dev/null 2>&1 &
    for _ in $(seq 20); do [ "$(readlink /opt/my-app/current)" != releases/9.1.0 ] || break; sleep 0.5; done
    refuse 2 "Another update of my-app is running" "${update[@]}" 1.0.0 "$address"
    kill -HUP $!
    ! wait $! || die "it should end with an error"
    expect "1.1.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    # The same when the terminal is gone, or whoever reads the messages: the way back must not end at its first message.
    python3 - "${update[@]}" 9.1.0 "$address" 8 << 'EOT' || die "without its terminal, it ends with another exit code"
import os, pty, sys, time
pid, terminal = pty.fork()
if pid == 0: os.execv(sys.argv[1], sys.argv[1:])
time.sleep(3)
os.close(terminal)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) != 1)
EOT
    expect "1.1.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    code=0
    "${update[@]}" 9.1.0 "$address" 8 2>&1 | true || code=${PIPESTATUS[0]}
    [ "$code" -eq 1 ] || die "exit code $code without a reader"
    expect "1.1.0 from-the-file" curl -fsS http://127.0.0.1:8080/
    # The link cannot be changed: that is not a success
    mkdir /opt/my-app/current.new
    refuse 2 "could not be changed" "${update[@]}" 1.0.0 "$address"
    rm -r /opt/my-app/current.new
    chmod 777 /opt/my-app/releases
    refuse 2 "Not only root can change /opt/my-app/releases." "${update[@]}" 1.0.0 "$address"
    chmod 755 /opt/my-app/releases
    # A proxy of the company knows nothing about this server
    expect "1.0.0 runs" env http_proxy=http://127.0.0.1:9 "${update[@]}" 1.0.0 "$address"
    kill -9 "$(systemctl show -p MainPID --value my-app)"
    wait_for 20 curl -fsS http://127.0.0.1:8080/

    # The real restic, with a folder in the place of the storage
    restic_from_image
    section linux.md 7
    expect "Result=success" systemctl show -p Result my-app-backup.service
    expect "my-app-backup.timer" systemctl list-timers --no-pager
    systemctl start my-app-backup || die "the second run fails: $(log my-app-backup)"
    RESTIC_REPOSITORY=/mnt/ptk-repository RESTIC_PASSWORD=x restic restore latest --target /tmp/restored > /dev/null
    cmp /var/lib/my-app/marker /tmp/restored/var/lib/my-app/marker || die "the restored data is different"
    # The line for a database, with a stand-in for PostgreSQL. A link of the application must not decide where root writes.
    line=$(grep '^ExecStartPre=.*pg_dump' "$REPO/docs/by-hand/linux.md")
    [[ "$line" == *"runuser -u postgres -- pg_dump --format=custom my_database"* ]] || die "the line for the database is: $line"
    sed -i "0,/^ExecStart=/s||${line/runuser -u postgres -- pg_dump --format=custom my_database/echo a dump}\n&|" /etc/systemd/system/my-app-backup.service
    ln -s /etc/ptk-victim /var/lib/my-app/database.dump
    systemctl daemon-reload
    systemctl start my-app-backup || die "the backup with a database fails: $(log my-app-backup)"
    [ ! -e /etc/ptk-victim ] || die "root has written through a link of the application"
    rm /var/lib/my-app/database.dump
    [ "$(stat -c '%U %a' /var/lib/my-app-backup /var/lib/my-app-backup/database.dump | paste -sd' ')" == "root 700 root 600" ] || die "others can read the dump"
    RESTIC_REPOSITORY=/mnt/ptk-repository RESTIC_PASSWORD=x restic restore latest --target /tmp/restored > /dev/null
    expect "a dump" cat /tmp/restored/var/lib/my-app-backup/database.dump
    # The page after this one, with the application that runs now
    go_live() {
        local RAN=() out before
        # What a test machine cannot do: install packages, and change the firewall of the computer around it
        # shellcheck disable=SC2329 # the commands of the page call them
        {
            dnf() { [[ "$*" =~ ^install\ -y\ (dnf-automatic|firewalld)$ ]] || die "dnf $*"; }
            ufw() { [[ "$*" =~ ^(allow\ (OpenSSH|80/tcp|443/tcp)|--force\ enable)$ ]] || die "ufw $*"; }
            firewall-cmd() { [[ "$*" =~ ^(--permanent\ --add-service=http\ --add-service=https|--reload)$ ]] || die "firewall-cmd $*"; }
        }
        visitors 5
        systemctl start "$ssh"
        rm -rf /var/log/journal
        out=$(checked 1 my-app)
        has_line "$out" "FIX   Security updates are not installed by themselves" "FIX   The logs are gone after a restart" "FIX   The certificate ends within 14 days" \
            "LOOK  Nobody gets a message when my-app-backup does not run any more"
        section go-live-linux.md 1 "/enable --now firewalld/d"
        expect "passwordauthentication no" sshd -T
        expect "permitrootlogin no" sshd -T
        section go-live-linux.md 2
        [ "$(calls /alive)" -eq 1 ] || die "the monitoring got $(calls /alive) calls after one backup"
        mkdir /tmp/other-computer
        cp /etc/my-app-backup/restic.env /tmp/other-computer/
        before=$PWD
        cd /tmp/other-computer
        section go-live-linux.md 3
        cmp /var/lib/my-app/marker restored/var/lib/my-app/marker || die "the restored data is different"
        [ -f restored/opt/my-app/my-app.env ] || die "the passwords are not where the page says"
        cd "$before"
        unset RESTIC_REPOSITORY RESTIC_PASSWORD
        out=$(section go-live-linux.md 4 2>&1) || true
        RAN+=(4)
        has_line "$out" "FIX   The certificate ends within 14 days"
        visitors 90
        out=$("$BY_HAND/linux/production-check.sh" my-app https://app.example.com/health 2>&1) || true
        only_the_machine "$out"
        has_line "$out" "ok    It runs" "ok    It starts with the server" "ok    Each version has a folder of its own" "ok    No secret in the service file" \
            "ok    Only root can read /opt/my-app/my-app.env" "ok    It runs as the account my-app" "ok    Only root and the account my-app can read the program" "ok    It listens only on this server" "ok    It has few rights" \
            "ok    https://app.example.com/health answers, with a certificate that is accepted" "ok    The certificate is good for more than 14 days" \
            "ok    http://app.example.com leads to HTTPS" "ok    The backup ran without an error the last time" "ok    The backup reports to your monitoring" \
            "ok    SSH accepts no passwords" " to look at."
        every_section_ran go-live-linux.md
    }
    go_live
    # The public address does not work from here, but the proxy on this server does
    hosts=$(sed 's/^127.0.0.1 app.example.com/127.0.0.2 app.example.com/' /etc/hosts)
    echo "$hosts" > /etc/hosts
    out=$("$BY_HAND/linux/production-check.sh" my-app https://app.example.com/health 2>&1) || true
    has_line "$out" "LOOK  https://app.example.com/health does not work from here: curl:" "ok    https://app.example.com/health answers on this server" \
        "ok    The certificate is good for more than 14 days" "ok    http://app.example.com leads to HTTPS"
    hosts=$(sed 's/^127.0.0.2 app.example.com/127.0.0.1 app.example.com/' /etc/hosts)
    echo "$hosts" > /etc/hosts
    # What somebody can do wrong, and that no password is printed
    chmod 644 /opt/my-app/my-app.env
    mkdir -p /etc/systemd/system/my-app.service.d /etc/letsencrypt/live/app.example.com
    printf '%s\n' '[Service]' 'User=' 'ProtectSystem=no' 'CapabilityBoundingSet=~' 'SystemCallFilter=' 'Environment=COLOR=red "API_TOKEN=do not print" DB_PASSWORD_FILE=/x' > /etc/systemd/system/my-app.service.d/test.conf
    systemctl daemon-reload
    # As it was in this guide until 2026-12-27
    chmod 755 /opt/my-app
    systemctl disable -q my-app
    systemctl stop my-app my-app-backup.timer ptk-visitors
    out=$(checked 1 my-app)
    has_line "$out" "FIX   It does not run" "every user of the server can read them in the service file: API_TOKEN" "FIX   Other users can read /opt/my-app/my-app.env" \
        "FIX   It runs as root" "FIX   https://app.example.com/health does not work" "FIX   The backup is not scheduled"
    [[ "$out" != *"do not print"* && "$out" != *from-the-file* && "$out" != *DB_PASSWORD_FILE* ]] || die "it prints too much: $out"
    rm -r /etc/systemd/system/my-app.service.d
    sed -i 's|http://127.0.0.1:8099/alive|https://hc-ping.com/YOUR-ID|' /etc/systemd/system/my-app-backup.service
    systemctl daemon-reload
    chmod 600 /opt/my-app/my-app.env
    systemctl enable -q --now my-app my-app-backup.timer
    visitors 90
    out=$(checked 1 my-app)
    has_line "$out" "FIX   Every user of this server can read the program" 'Run: sudo chgrp my-app "/opt/my-app" && sudo chmod 750 "/opt/my-app"'
    chgrp my-app /opt/my-app
    chmod 750 /opt/my-app
    out=$(checked 1 my-app)
    has_line "$out" "ok    Only root and the account my-app can read the program" "FIX   Nothing renews the certificate" "LOOK  Nobody gets a message when my-app-backup does not run any more" # the address is still the example
    refuse 2 "is not an address that starts with https://" "$BY_HAND/linux/production-check.sh" my-app http://app.example.com
    refuse 2 "needs a name and the address" "$BY_HAND/linux/production-check.sh" my-app
    refuse 2 "There is neither" "$BY_HAND/linux/production-check.sh" ptk-nosuch https://app.example.com
    refuse 2 "is not a name" "$BY_HAND/linux/production-check.sh" ../x https://app.example.com

    # A place that is gone is an error, and not a new and empty repository
    mv /mnt/ptk-repository /mnt/ptk-away
    ! systemctl start my-app-backup 2> /dev/null || die "a backup without its place counts as good"
    [ ! -e /mnt/ptk-repository ] || die "it has created a new place"
    [ "$(calls /alive)" -eq 1 ] || die "the monitoring hears of a success after a backup that failed"
    rm -rf /mnt/ptk-away

    section linux.md 9
    ! active my-app || die "it still runs"
    [ -f /var/lib/my-app/marker ] && [ -f /opt/my-app/my-app.env ] || die "the data is gone"
    every_section_ran linux.md
}

test_by_hand_docker() {
    trap 'set +e; cd /; docker rm -f ptk-other; docker compose -p my-app down -v; docker compose -p ptk-loose down -v; docker rmi ptk/loose:latest; clean_visitors; systemctl disable --now my-app-backup.timer my-app-offsite.timer; rm -rf /etc/systemd/system/my-app-* /opt/my-app /opt/ptk-loose /var/backups/my-app /etc/my-app-offsite /mnt/ptk-repository /tmp/restored /usr/bin/restic; systemctl daemon-reload; docker rmi $(docker images -q ghcr.io/me/my-app)' EXIT
    local version RAN=() out image=ghcr.io/me/my-app update=("$BY_HAND/docker/update.sh" /opt/my-app)
    # An application with a data folder of its own and a health check. In 9.0.0, the check never succeeds.
    # Nobody knows about 9.1.0 for a long time.
    for version in 1.0.0 1.1.0 9.0.0 9.1.0; do
        docker build -q -t "$image:$version" - > /dev/null << EOT
FROM nginx/nginx-unprivileged:1.31-alpine
USER root
RUN mkdir /data && chown 101 /data && echo $version > /usr/share/nginx/html/health
USER 101
HEALTHCHECK --interval=$([ "$version" == 9.1.0 ] && echo 600 || echo 1)s --retries=3 CMD [ $version != 9.0.0 ] && wget -qO- http://127.0.0.1:8080/health
EOT
    done
    # shellcheck disable=SC2329 # sudoedit calls it
    edit() {
        case "$1" in
            */restic.env) printf '%s\n' RESTIC_REPOSITORY=/mnt/ptk-repository RESTIC_PASSWORD=x > "$1" ;;
            *.env) grep -q SECRET "$1" || echo "SECRET='from \$the #file'" >> "$1" ;;
        esac
    }
    restic_from_image
    section docker.md 2
    section docker.md 2
    [ "$(stat -c '%U %a' /opt/my-app/my-app.env)" == "root 600" ] || die "others can read the passwords"
    section docker.md 3
    section docker.md 4
    expect 1.0.0 curl -fsS http://127.0.0.1:8080/health
    expect 'from $the #file' docker exec my-app-app-1 printenv SECRET
    [ "$(docker port my-app-app-1)" == "8080/tcp -> 127.0.0.1:8080" ] || die "it is open to others: $(docker port my-app-app-1)"
    expect '[ALL] true [no-new-privileges:true] 1073741824 500 local' docker inspect -f \
        '{{.HostConfig.CapDrop}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.SecurityOpt}} {{.HostConfig.Memory}} {{.HostConfig.PidsLimit}} {{.HostConfig.LogConfig.Type}}' my-app-app-1
    docker exec my-app-app-1 sh -c 'echo kept > /data/marker'

    section docker.md 5
    expect 1.1.0 curl -fsS http://127.0.0.1:8080/health
    cp /opt/my-app/compose.yaml /tmp/before.yaml
    refuse 2 "is not a version" "${update[@]}" "$image:latest"
    refuse 2 "is not an image with a version" "${update[@]}" "$image"
    refuse 2 "has no line with this image" "${update[@]}" ghcr.io/me/other:1.0.0
    refuse 2 "could not be downloaded" "${update[@]}" "$image:7.0.0"
    refuse 1 "The version from before runs again." "${update[@]}" "$image:9.0.0" 30
    cmp /tmp/before.yaml /opt/my-app/compose.yaml || die "the file has changed"
    expect 1.1.0 curl -fsS http://127.0.0.1:8080/health
    expect kept docker exec my-app-app-1 cat /data/marker
    # Nobody reads the messages any more
    code=0
    "${update[@]}" "$image:9.0.0" 30 2>&1 | head -n 1 > /dev/null || code=${PIPESTATUS[0]}
    [ "$code" -eq 1 ] || die "exit code $code without a reader"
    cmp /tmp/before.yaml /opt/my-app/compose.yaml || die "the file has changed"
    expect 1.1.0 curl -fsS http://127.0.0.1:8080/health
    # The terminal is closed in the middle, which reaches everything that runs in it
    setsid "${update[@]}" "$image:9.1.0" 100 > /dev/null 2>&1 &
    wait_for 30 bash -c '[ "$(docker inspect -f "{{.Config.Image}}" my-app-app-1)" == ghcr.io/me/my-app:9.1.0 ]'
    refuse 2 "Another update is running" "${update[@]}" "$image:1.0.0"
    kill -HUP -- "-$!"
    code=0
    wait $! || code=$?
    [ "$code" -eq 1 ] || die "exit code $code after the terminal was closed"
    cmp /tmp/before.yaml /opt/my-app/compose.yaml || die "the file has changed"
    expect 1.1.0 curl -fsS http://127.0.0.1:8080/health
    # Ctrl+C, and once more during the way back. Docker listens for this key itself, and must not stop the version from before.
    python3 - "${update[@]}" "$image:9.1.0" 100 << 'EOT' || die "Ctrl+C ends it with another exit code"
import os, pty, subprocess, sys, threading, time
pid, terminal = pty.fork()
if pid == 0: os.execv(sys.argv[1], sys.argv[1:])
output = bytearray()
def read():
    try:
        while True: output.extend(os.read(terminal, 1000))
    except OSError: pass
threading.Thread(target=read, daemon=True).start()
def wait_for(condition):
    end = time.time() + 40
    while not condition():
        if time.time() > end: sys.exit("nothing happens: " + output.decode())
        time.sleep(0.1)
image = ["docker", "inspect", "-f", "{{.Config.Image}} {{.State.Running}}", "my-app-app-1"]
wait_for(lambda: subprocess.run(image, capture_output=True, text=True).stdout.strip() == sys.argv[3] + " true")
os.write(terminal, b"\x03")
wait_for(lambda: b"Starting the version from before" in output)
for _ in range(4):
    time.sleep(0.5)
    os.write(terminal, b"\x03")
code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
sys.exit(0 if code == 1 and b"The version from before runs again." in output else f"exit code {code}: " + output.decode())
EOT
    cmp /tmp/before.yaml /opt/my-app/compose.yaml || die "the file has changed"
    expect 1.1.0 curl -fsS http://127.0.0.1:8080/health
    mkdir /opt/my-app/compose.yaml.update
    refuse 2 "could not be written" "${update[@]}" "$image:1.0.0"
    cmp /tmp/before.yaml /opt/my-app/compose.yaml || die "the file has changed"

    # The backup, and the restore after a loss. The two blocks of this step run one after the other, so the loss is in between.
    section docker.md 6 's|^file=|docker exec my-app-app-1 rm /data/marker; docker exec my-app-app-1 touch /data/later; &|'
    expect "Result=success" systemctl show -p Result my-app-backup.service
    expect kept docker exec my-app-app-1 cat /data/marker
    ! docker exec my-app-app-1 test -e /data/later || die "a file from after the backup is still there"
    expect ./later tar -tzf /var/backups/my-app/before-restore-*.tar.gz
    [ "$(docker exec my-app-app-1 stat -c %u /data /data/marker | sort -u)" == 101 ] || die "the owner has changed"
    docker exec my-app-app-1 touch /data/new || die "it cannot write any more"
    [ "$(stat -c %a /var/backups/my-app)" == 700 ] || die "others can read the backups"
    # A damaged or missing archive stops before anything is deleted
    head -c 40 /var/backups/my-app/data-*.tar.gz > /tmp/damaged.tar.gz
    refuse 2 "is not complete" "$BY_HAND/docker/restore.sh" /opt/my-app my-app_data /tmp/damaged.tar.gz
    refuse 2 "There is no" "$BY_HAND/docker/restore.sh" /opt/my-app my-app_data /var/backups/my-app/
    # A restore goes on when nobody reads its messages any more
    docker exec my-app-app-1 touch /data/later
    "$BY_HAND/docker/restore.sh" /opt/my-app my-app_data /var/backups/my-app/data-*.tar.gz 2>&1 | true
    expect kept docker exec my-app-app-1 cat /data/marker
    ! docker exec my-app-app-1 test -e /data/later || die "the restore has stopped in the middle"
    docker run -d --name ptk-other -v my-app_data:/data alpine:3.25 sleep 600 > /dev/null
    refuse 2 "Another container uses my-app_data: /ptk-other" "$BY_HAND/docker/restore.sh" /opt/my-app my-app_data /var/backups/my-app/data-*.tar.gz
    docker rm -f ptk-other > /dev/null
    expect kept docker exec my-app-app-1 cat /data/marker
    refuse 2 "This needs a volume" "$BY_HAND/docker/backup.sh"
    # Only old ones are deleted, and no volume is created by a typing error
    touch -d "20 days ago" /var/backups/my-app/data-old.tar.gz
    refuse 2 "nosuch" "$BY_HAND/docker/backup.sh" ptk_nosuch /var/backups/my-app
    [ -e /var/backups/my-app/data-old.tar.gz ] || die "it has deleted something without a new backup"
    "$BY_HAND/docker/backup.sh" my-app_data /var/backups/my-app 14 > /dev/null
    [ ! -e /var/backups/my-app/data-old.tar.gz ] || die "the old one is still there"
    ! docker volume inspect ptk_nosuch > /dev/null 2>&1 || die "it has created a volume"

    # The copy in another place, and the check
    section docker.md 7
    expect "Result=success" systemctl show -p Result my-app-offsite.service
    RESTIC_REPOSITORY=/mnt/ptk-repository RESTIC_PASSWORD=x restic restore latest --target /tmp/restored > /dev/null
    expect ./marker tar -tzf "$(find /tmp/restored/var/backups/my-app -name 'data-*.tar.gz' | sort | tail -n 1)"
    [ -f /tmp/restored/opt/my-app/my-app.env ] && [ -f /tmp/restored/opt/my-app/compose.yaml ] || die "the passwords or compose.yaml are not in the copy"
    visitors 90
    out=$("$BY_HAND/linux/production-check.sh" my-app https://app.example.com/health 2>&1) || true
    only_the_machine "$out" 'The logs are gone\|Security updates\|SSH accepts' # step 1 of the next page repairs these
    has_line "$out" "ok    Docker starts with the server" "ok    my-app-app-1 comes back after a crash" "ok    my-app-app-1 is healthy" "ok    ghcr.io/me/my-app:1.1.0 is a fixed version" \
        "ok    No secret in compose.yaml" "ok    Only root can read /opt/my-app/my-app.env" "ok    my-app-app-1 has no special rights of root" "ok    my-app-app-1 cannot change its own files" \
        "ok    https://app.example.com/health answers" "ok    The copy on this server ran" "ok    The copy in another place ran" \
        "LOOK  Nobody gets a message when my-app-offsite does not run any more"
    # An application without any of this
    mkdir -p /opt/ptk-loose
    docker tag nginx:1.31-alpine ptk/loose:latest
    printf '%s\n' 'services:' '  web:' '    image: ptk/loose:latest' '    ports: ["18090:80"]' '    environment:' '      DB_PASSWORD: do-not-print' '      API_TOKEN: ${TOKEN:-}' '  prepare:' '    image: alpine:3.25' '    command: [sh, -c, exit 0]' '  broken:' '    image: alpine:3.25' '    command: [sh, -c, exit 1]' > /opt/ptk-loose/compose.yaml
    docker compose -f /opt/ptk-loose/compose.yaml -p ptk-loose up -d > /dev/null 2>&1
    wait_for 20 bash -c '[ "$(docker ps -aq --filter label=com.docker.compose.project=ptk-loose --filter status=exited | wc -l)" -eq 2 ]'
    out=$(checked 1 ptk-loose)
    has_line "$out" "LOOK  ptk-loose-prepare-1 has ended without an error" "FIX   ptk-loose-broken-1 is exited" "FIX   ptk-loose-web-1 does not come back after a restart" "FIX   ptk-loose-web-1 has no health check" "FIX   ptk/loose:latest is no fixed version" \
        "These look like secrets in /opt/ptk-loose/compose.yaml: DB_PASSWORD" "FIX   ptk-loose-web-1 runs as root" "LOOK  There is no job named ptk-loose-backup"
    [[ "$out" != *do-not-print* && "$out" != *API_TOKEN* ]] || die "it prints too much: $out"
    docker compose -p ptk-loose down > /dev/null 2>&1
    has_line "$(checked 1 ptk-loose)" "FIX   None of its containers runs"

    section docker.md 9
    [ -z "$(docker ps -aq --filter label=com.docker.compose.project=my-app)" ] || die "it is still there"
    docker volume inspect my-app_data > /dev/null || die "the data is gone"
    every_section_ran docker.md
}

# What both guides for HTTPS need, and what a test machine cannot do: a firewall, SELinux, and a certificate from the internet
prepare_https() {
    live=/etc/letsencrypt/live/app.example.com
    # shellcheck disable=SC2329 # the commands of the page call them
    {
        dnf() { [[ "$*" =~ ^install\ -y\ (nginx|httpd\ mod_ssl)$ ]] || die "dnf $*"; }
        ufw() { :; }
        setsebool() { :; }
        firewall-cmd() { :; }
        certbot() {
            mkdir -p "$live"
            openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=app.example.com -addext subjectAltName=DNS:app.example.com \
                -keyout "$live/privkey.pem" -out "$live/fullchain.pem" 2> /dev/null
        }
    }
    echo "127.0.0.1 app.example.com" >> /etc/hosts
    work=$(mktemp -d)
    cat > "$work/server.py" << 'EOT'
import http.server
class Handler(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(200); self.end_headers()
    def do_GET(self):
        self.do_HEAD()
        self.wfile.write(" ".join(self.headers.get(name, "-") for name in ("Host", "X-Forwarded-Proto", "X-Forwarded-For")).encode())
http.server.HTTPServer(("127.0.0.1", 8080), Handler).serve_forever()
EOT
    systemd-run -q --unit ptk-backend python3 "$work/server.py"
    wait_for 20 curl -fsS http://127.0.0.1:8080/
    cd "$work"
    touch fullchain.pem privkey.pem
}

# shellcheck disable=SC2329 # the traps call it
clean_https() {
    systemctl stop ptk-backend
    rm -rf /etc/letsencrypt /etc/ssl/my-app "$work"
    hosts=$(grep -v app.example.com /etc/hosts)
    echo "$hosts" > /etc/hosts
}

# The steps after the installation are the same for both servers: https_works <page>
https_works() {
    local out
    section "$1" 2
    [ "$(stat -c %a /etc/ssl/my-app/privkey.pem)" == 600 ] || die "others can read the key"
    section "$1" 3
    # For a moment after a reload, processes with the old and the new configuration answer in turn
    wait_for 20 bash -c 'for _ in $(seq 10); do curl -sI http://app.example.com | grep -i "^location: https" || exit 1; sleep 0.1; done'
    out=$(section "$1" 5 's/^curl /curl --insecure /; s/:8080/:8081/')
    grep -qi '^location: https://app.example.com/' <<< "$out" || die "HTTP does not lead to HTTPS: $out"
    grep -q '^HTTP/.* 200' <<< "$out" || die "the application does not answer: $out"
    grep -q '^refused, good' <<< "$out" || die "old TLS is accepted: $out"
    RAN+=(5)
    expect "app.example.com https 127.0.0.1" curl --insecure -fsS -H 'X-Forwarded-For: 1.2.3.4' https://app.example.com/
    ! curl --insecure -sI https://app.example.com/ | grep -i strict-transport || die "it binds browsers to HTTPS too early"
    [ "$1" == https.md ] || expect "the old site" curl -fsS http://www.example.com/
    section "$1" 6
    wait_for 10 bash -c 'curl --insecure -sI https://app.example.com/ | grep -i strict-transport-security'
    section "$1" Remove
    # On the RHEL family, Apache has a site for HTTPS of its own, which may answer now.
    wait_for 10 bash -c '! curl --insecure -fsS https://app.example.com/ | grep "app.example.com https"'
    every_section_ran "$1"
}

test_by_hand_https() {
    trap 'set +e; systemctl disable --now nginx; rm -f /etc/nginx/conf.d/my-app.conf; clean_https' EXIT
    local RAN=()
    prepare_https
    section https.md 1
    systemctl start nginx # Debian starts it at the installation
    https_works https.md
}

test_by_hand_apache() {
    trap 'set +e; systemctl disable --now "$server"; rm -f /etc/apache2/sites-*/my-app.conf /etc/httpd/conf.d/{my-app,00-existing}.conf; clean_https' EXIT
    # The trap needs the others also after the end of this function.
    local RAN=()
    server=httpd
    [ ! -e /etc/debian_version ] || server=apache2
    prepare_https
    echo "127.0.0.1 www.example.com # app.example.com" >> /etc/hosts
    echo "the old site" > /var/www/html/index.html
    section https-apache.md 1
    # The page says how a site that was there before survives
    [ "$server" == apache2 ] || awk '/^```/ { on = $0 == "```apache"; next } on' "$REPO/docs/by-hand/https-apache.md" > /etc/httpd/conf.d/00-existing.conf
    https_works https-apache.md
    expect "the old site" curl -fsS http://www.example.com/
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
