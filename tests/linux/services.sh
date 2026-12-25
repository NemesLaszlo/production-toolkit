#!/usr/bin/env bash
# Installs, updates, breaks and removes real services. Needs root, systemd and Docker, and leaves nothing behind.
# Run it on a machine for tests, such as a CI runner, or in a container with tests/linux/run-in-docker.sh.
#   sudo tests/linux/services.sh [filter]    for example test_docker_
# The groups program, update, job, docker, compose and production do not depend on each other and can run at the same time. The group
# engine restarts Docker, so it runs alone.
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

ROOT=/opt/sdt-tests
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
    trap 'remove_app sdt-args' EXIT
    local dir
    dir=$(app sdt-args TYPE=program COMMAND=./app 'ARGUMENT=a "b" $HOME ${X} 100% \n '"'c'" 'ARGUMENT=' 'ENV=TEXT=50% "x" $y \z' ENV_FILE=./secrets.env)
    printf 'SECRET=from the file\n' > "$dir/secrets.env"
    chmod 600 "$dir/secrets.env"
    script "$dir/app" << 'EOT'
printf 'arg=[%s]\n' "$@"
echo "env=[$TEXT] [$SECRET] state=$STATE_DIRECTORY"
exec sleep 1000
EOT
    install_app sdt-args > /dev/null
    wait_for 5 log_has sdt-args 'arg=[a "b" $HOME ${X} 100% \n '"'c']"
    wait_for 5 log_has sdt-args 'env=[50% "x" $y \z] [from the file] state=/var/lib/sdt-args'
}

test_program_cannot_change_itself() {
    trap 'remove_app sdt-write' EXIT
    local dir
    dir=$(app sdt-write TYPE=program COMMAND=./app WRITABLE_PATH=./data)
    script "$dir/app" << 'EOT'
if echo x 2> /dev/null > app; then echo "program: writable"; else echo "program: protected"; fi
if echo x > data/file; then echo "data: writable"; fi
if echo x > "$STATE_DIRECTORY/file"; then echo "state: writable"; fi
exec sleep 1000
EOT
    install_app sdt-write > /dev/null
    wait_for 5 log_has sdt-write "state: writable"
    log_has sdt-write "program: protected" || die "$(log sdt-write)"
    log_has sdt-write "data: writable" || die "$(log sdt-write)"
}

# systemd rates the rights of a service from 0 (none) to 10 (all). Without the sandbox it is more than 9.
test_program_sandbox_leaves_few_rights() {
    trap 'remove_app sdt-sandbox' EXIT
    local dir score
    dir=$(app sdt-sandbox TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app sdt-sandbox > /dev/null
    [ "$(stat -c %U "/proc/$(systemctl show -p MainPID --value sdt-sandbox)")" == sdt-sandbox ] || die "it does not run as its own account"
    score=$(systemd-analyze security sdt-sandbox --no-pager | sed -n 's/.*exposure level for .*: \([0-9.]*\) .*/\1/p')
    [[ "$score" =~ ^[0-2]\. ]] || die "systemd rates the service with $score"
}

test_program_low_port_without_root() {
    trap 'remove_app sdt-port' EXIT
    app sdt-port TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=--bind ARGUMENT=127.0.0.1 ARGUMENT=81 \
        ALLOW_LOW_PORTS=yes HEALTH_URL=http://127.0.0.1:81/ > /dev/null
    expect "sdt-port is running" install_app sdt-port
}

# The variables of a company network must not lead the health check away from this server.
test_program_health_check_does_not_use_a_proxy() {
    trap 'remove_app sdt-proxy' EXIT
    app sdt-proxy TYPE=program COMMAND=python3 ARGUMENT=-m ARGUMENT=http.server ARGUMENT=--bind ARGUMENT=127.0.0.1 ARGUMENT=18093 \
        HEALTH_URL=http://127.0.0.1:18093/ HEALTH_TIMEOUT=10 > /dev/null
    unset no_proxy NO_PROXY # they would hide a mistake
    export http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9
    expect "sdt-proxy is running" install_app sdt-proxy
}

test_program_crash_is_restarted_but_exit_78_is_not() {
    trap 'remove_app sdt-crash' EXIT
    local dir pid
    dir=$(app sdt-crash TYPE=program COMMAND=./app RESTART_DELAY=1 WRITABLE_PATH=./data)
    script "$dir/app" << 'EOT'
[ ! -e data/stop ] || exit 78
exec sleep 1000
EOT
    install_app sdt-crash > /dev/null
    pid=$(systemctl show -p MainPID --value sdt-crash)
    kill -9 "$pid"
    sleep 2
    wait_for 5 active sdt-crash
    [ "$(systemctl show -p MainPID --value sdt-crash)" != "$pid" ] || die "still the same process"
    touch "$dir/data/stop"
    kill -9 "$(systemctl show -p MainPID --value sdt-crash)"
    sleep 4
    [ "$(systemctl show -p ActiveState --value sdt-crash)" == failed ] || die "exit code 78 was restarted"
}

test_update_that_fails_puts_the_old_version_back() {
    trap 'remove_app sdt-rollback' EXIT
    local dir
    dir=$(app sdt-rollback TYPE=program COMMAND=./app ARGUMENT=1)
    script "$dir/app" << 'EOT'
echo "version $1"
[ "$1" = 1 ] || exit 3
exec sleep 1000
EOT
    install_app sdt-rollback > /dev/null
    sed -i 's/ARGUMENT=1/ARGUMENT=2/' "$dir/service.conf"
    refuse 1 "Putting the previous version back" install_app sdt-rollback
    wait_for 5 active sdt-rollback
    expect '"1"' grep ExecStart /etc/systemd/system/sdt-rollback.service
}

test_update_from_a_pipeline_can_only_choose_the_version() {
    trap 'remove_app sdt-deploy' EXIT
    local dir version
    dir=$(app sdt-deploy TYPE=program COMMAND=./releases/1.0.0/app)
    for version in 1.0.0 1.1.0 1.2.0; do
        mkdir -p "$dir/releases/$version"
        script "$dir/releases/$version/app" <<< "echo version $version; [ $version != 1.2.0 ] || exit 3; exec sleep 1000"
    done
    sed -e 's|^BEFORE=.*|BEFORE=releases/|' -e "s|^TOOLKIT=.*|TOOLKIT=$REPO|" "$REPO/pipeline/deploy.sh" > "$dir/deploy.sh"
    chmod 755 "$dir/deploy.sh"
    expect "sdt-deploy is running" "$dir/deploy.sh" 1.0.0
    expect "sdt-deploy is running" "$dir/deploy.sh" 1.1.0
    expect "releases/1.1.0/app" grep COMMAND "$dir/service.conf"
    refuse 1 "Putting the previous version back" "$dir/deploy.sh" 1.2.0
    expect "releases/1.1.0/app" grep COMMAND "$dir/service.conf"
    refuse 2 "is not a version" "$dir/deploy.sh" "1.1.0; touch $dir/evil"
    refuse 2 "is not a version" "$dir/deploy.sh" $'1.1.0\nACCOUNT=root'
    [ ! -e "$dir/evil" ] || die "the argument was executed"
    wait_for 5 active sdt-deploy
    log_has sdt-deploy "version 1.1.0" || die "$(log sdt-deploy)"

    # The connection is lost while the installer waits: the new version runs, and the files say so.
    "$dir/deploy.sh" 1.0.0 2>&1 | sed -u '/Writing/q' > /dev/null || true
    expect "releases/1.0.0/app" grep COMMAND "$dir/service.conf"
    expect "releases/1.0.0/app" grep ExecStart /etc/systemd/system/sdt-deploy.service
    # The terminal is closed: the old version runs, and the files say so.
    setsid "$dir/deploy.sh" 1.1.0 > /dev/null 2>&1 &
    wait_for 20 grep -q releases/1.1.0 /etc/systemd/system/sdt-deploy.service
    kill -HUP -- "-$!"
    wait "$!" || true
    expect "releases/1.0.0/app" grep COMMAND "$dir/service.conf"
    expect "releases/1.0.0/app" grep ExecStart /etc/systemd/system/sdt-deploy.service
    wait_for 5 active sdt-deploy

    # Nothing would be replaced, and the old version would be reported as the new one.
    for version in v1.0.0 1.0 1.0.0-rc.1 1.0.0@sha256:0; do
        sed -i "s|^COMMAND=.*|COMMAND=./releases/$version/app|" "$dir/service.conf"
        refuse 2 "has to be a version" "$dir/deploy.sh" 1.1.0
        expect "releases/$version/app" grep COMMAND "$dir/service.conf"
    done
}

test_update_that_is_interrupted_puts_the_old_version_back() {
    trap 'remove_app sdt-break' EXIT
    local dir installer
    dir=$(app sdt-break TYPE=program COMMAND=./app ARGUMENT=1)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app sdt-break > /dev/null
    # Nothing answers there, so the installer waits.
    printf '%s\n' HEALTH_URL=http://127.0.0.1:9/ HEALTH_TIMEOUT=300 >> "$dir/service.conf"
    sed -i 's/ARGUMENT=1/ARGUMENT=2/' "$dir/service.conf"
    "$INSTALL" --config "$dir/service.conf" > "$dir/output" 2>&1 &
    installer=$!
    wait_for 10 grep -q '"2"' /etc/systemd/system/sdt-break.service
    sleep 2
    kill -HUP "$installer"
    ! wait "$installer" || die "the exit code is 0"
    expect "the installation was interrupted" cat "$dir/output"
    wait_for 5 active sdt-break
    expect '"1"' grep ExecStart /etc/systemd/system/sdt-break.service
}

test_update_leaves_a_foreign_timer_and_account_alone() {
    trap 'remove_app sdt-names; rm -f /etc/systemd/system/sdt-names.timer; systemctl daemon-reload' EXIT
    local dir
    dir=$(app sdt-names TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    printf '[Timer]\nOnCalendar=yearly\nUnit=other.service\n' > /etc/systemd/system/sdt-names.timer
    systemctl daemon-reload
    refuse 2 "A timer named sdt-names already exists" install_app sdt-names
    [ -f /etc/systemd/system/sdt-names.timer ] || die "the timer is gone"
    rm /etc/systemd/system/sdt-names.timer
    systemctl daemon-reload
    useradd --system sdt-names
    refuse 2 "An account named sdt-names already exists" install_app sdt-names
    userdel sdt-names
    install_app sdt-names > /dev/null
    # The account that the toolkit created itself is used again.
    expect "userdel sdt-names" "$UNINSTALL" --name sdt-names
    expect "sdt-names is running" install_app sdt-names
}

test_update_refuses_a_folder_above_that_others_can_change() {
    trap 'rm -rf "$ROOT/shared"; remove_app sdt-above' EXIT
    local dir
    dir=$(app sdt-above TYPE=program COMMAND=../shared/bin/app)
    mkdir -p "$ROOT/shared/bin"
    script "$ROOT/shared/bin/app" <<< 'exec sleep 1000'
    chgrp 65534 "$ROOT/shared"
    chmod 775 "$ROOT/shared"
    refuse 2 "$ROOT/shared" "$INSTALL" --config "$dir/service.conf" --check
    chmod 755 "$ROOT/shared"
    expect "All checks passed" "$INSTALL" --config "$dir/service.conf" --check
}

test_update_first_install_that_fails_leaves_no_service() {
    trap 'remove_app sdt-first' EXIT
    local dir
    dir=$(app sdt-first TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'echo "I am broken"; exit 5'
    refuse 1 "I am broken" install_app sdt-first
    [ ! -e /etc/systemd/system/sdt-first.service ] || die "the unit is still there"
}

test_update_check_that_fails_leaves_the_old_version_running() {
    trap 'chmod 755 $ROOT/sdt-check; remove_app sdt-check' EXIT
    local dir pid
    dir=$(app sdt-check TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    install_app sdt-check > /dev/null
    pid=$(systemctl show -p MainPID --value sdt-check)
    chmod 777 "$dir"
    refuse 2 "Other users can change what this service runs" install_app sdt-check
    chmod 755 "$dir"
    chmod o-x "$dir/app"
    refuse 2 "cannot run $dir/app" install_app sdt-check
    [ "$(systemctl show -p MainPID --value sdt-check)" == "$pid" ] || die "the service was restarted"
}

test_update_check_changes_nothing() {
    local dir
    dir=$(app sdt-dry TYPE=program COMMAND=./app WRITABLE_PATH=./data)
    trap 'rm -rf "$ROOT/sdt-dry"' EXIT
    script "$dir/app" <<< 'exec sleep 1000'
    expect "All checks passed" "$INSTALL" --config "$dir/service.conf" --check
    ! id sdt-dry > /dev/null 2>&1 || die "the account was created"
    [ ! -e "$dir/data" ] && [ ! -e /etc/systemd/system/sdt-dry.service ] || die "something was created"
}

test_update_leaves_a_foreign_service_alone() {
    local dir
    dir=$(app sdt-foreign TYPE=program COMMAND=./app)
    script "$dir/app" <<< 'exec sleep 1000'
    trap 'rm -rf "$ROOT/sdt-foreign" /etc/systemd/system/sdt-foreign.service; systemctl daemon-reload' EXIT
    printf '[Service]\nExecStart=/bin/sleep 1000\n' > /etc/systemd/system/sdt-foreign.service
    systemctl daemon-reload
    refuse 2 "did not create it" install_app sdt-foreign
    refuse 2 "left alone" "$UNINSTALL" --name sdt-foreign
    [ -f /etc/systemd/system/sdt-foreign.service ] || die "the unit is gone"
}

test_program_native_service_reports_that_it_is_ready() {
    trap 'remove_app sdt-notify' EXIT
    local dir
    dir=$(app sdt-notify TYPE=program COMMAND=python3 ARGUMENT=app.py NATIVE_SERVICE=yes)
    cat > "$dir/app.py" << 'EOT'
import os, socket, time
time.sleep(2)
address = os.environ["NOTIFY_SOCKET"]
with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s:
    s.sendto(b"READY=1", "\0" + address[1:] if address[0] == "@" else address)
time.sleep(1000)
EOT
    expect "sdt-notify is running" install_app sdt-notify
}

test_job_runs_on_schedule_and_on_demand() {
    trap 'remove_app sdt-job' EXIT
    local dir
    dir=$(app sdt-job TYPE=program COMMAND=./app "SCHEDULE=every 1m" WRITABLE_PATH=./data)
    script "$dir/app" <<< 'date +%s >> data/runs'
    expect "Next run" install_app sdt-job
    [ ! -e "$dir/data/runs" ] || die "it ran at once"
    systemctl start sdt-job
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

test_docker_health_check_of_the_image_decides() {
    trap 'remove_app sdt-health' EXIT
    local dir
    dir=$(app sdt-health TYPE=docker IMAGE=nginx:1.31-alpine "DOCKER_OPTION=--health-cmd=true" DOCKER_OPTION=--health-interval=1s)
    expect "starts as root" install_app sdt-health
    active sdt-health || die "it does not run"
    sed -i 's/--health-cmd=true/--health-cmd=false/' "$dir/service.conf"
    refuse 1 "reports unhealthy" install_app sdt-health
    wait_for 10 active sdt-health
    expect "--health-cmd=true" cat /etc/systemd/system/sdt-health.service
}

test_docker_leaves_a_foreign_container_alone() {
    trap 'docker rm -f sdt-other > /dev/null; remove_app sdt-other' EXIT
    app sdt-other TYPE=docker IMAGE=nginx:1.31-alpine > /dev/null
    docker run -d --name sdt-other nginx:1.31-alpine > /dev/null
    refuse 2 "this toolkit did not create it" install_app sdt-other
    expect true docker inspect -f '{{.State.Running}}' sdt-other
}

test_engine_restart_brings_the_container_back() {
    trap 'remove_app sdt-engine' EXIT
    app sdt-engine TYPE=docker IMAGE=nginx:1.31-alpine PORT=127.0.0.1:18090:80 HEALTH_URL=http://127.0.0.1:18090/ > /dev/null
    install_app sdt-engine > /dev/null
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
    [ "$(stat -c '%U %a' /etc/service-deployment-toolkit/example-compose.yaml)" == "root 600" ] || die "others can read the installed file"
    "$UNINSTALL" --name example-compose > /dev/null
    [ ! -e /etc/service-deployment-toolkit/example-compose.yaml ] || die "the installed file is left"
}

# Every step of docs/production/docker.md that does not need the internet.
test_production_example_survives_the_loss_of_its_data() {
    trap 'remove_app example-production-offsite; remove_app example-production-backup; remove_app example-production
        docker volume rm example-production_database sdt-restic > /dev/null 2>&1' EXIT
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
    echo VOLUME=sdt-restic:/repo >> "$dir/offsite/service.conf"
    "$INSTALL" --config "$dir/offsite/service.conf" > /dev/null
    systemctl start example-production-offsite || die "$(log example-production-offsite)"
    log_has example-production-offsite "no errors were found" || die "$(log example-production-offsite)"

    # The disk is lost: only the copy in the other place is left.
    "$UNINSTALL" --name example-production > /dev/null
    docker volume rm example-production_database > /dev/null
    rm "$dump"
    docker run --rm --env-file "$dir/offsite/restic.env" -v sdt-restic:/repo -v "$dir/restored:/restored" restic/restic:0.20.0 \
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
    docker create --name sdt-restic restic/restic:0.20.0 > /dev/null
    docker cp sdt-restic:/usr/bin/restic /usr/local/bin/restic 2> /dev/null
    docker rm sdt-restic > /dev/null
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
    trap 'remove_app sdt-hang' EXIT
    app sdt-hang TYPE=docker IMAGE=alpine:3.25 "SCHEDULE=daily 03:00" JOB_TIMEOUT=1 STOP_TIMEOUT=1 ARGUMENT=sleep ARGUMENT=1000 > /dev/null
    install_app sdt-hang > /dev/null
    # One minute is the shortest limit. A drop-in shortens it for the test.
    mkdir -p /etc/systemd/system/sdt-hang.service.d
    printf '[Service]\nTimeoutStartSec=5\n' > /etc/systemd/system/sdt-hang.service.d/test.conf
    systemctl daemon-reload
    ! systemctl start sdt-hang 2> /dev/null || die "the job did not run into its limit"
    rm -r /etc/systemd/system/sdt-hang.service.d
    ! docker container inspect sdt-hang > /dev/null 2>&1 || die "the container runs on"
}

run_tests "$@"
