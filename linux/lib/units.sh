# shellcheck shell=bash
# Turns the settings that config.sh has read into systemd units, and prints them. Changes nothing.
# shellcheck disable=SC2034,SC2153 # the scripts that load this file share its variables

# One word of an Environment, ReadWritePaths or Exec line. In a unit file, % starts a placeholder.
unit_quote() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    printf '"%s"' "${text//%/%%}"
}

# A whole command for an Exec line, where $ starts a variable as well.
exec_line() {
    local word out=""
    for word in "$@"; do
        word=$(unit_quote "$word")
        out+=" ${word//\$/\$\$}"
    done
    printf '%s' "${out# }"
}

systemd_version() { systemctl --version | awk 'NR == 1 { print int($2) }'; }

# Docker from a package runs as docker.service, Docker from a snap as snap.docker.dockerd.service.
docker_unit() {
    if ! systemctl cat docker.service > /dev/null 2>&1 && systemctl cat snap.docker.dockerd.service > /dev/null 2>&1; then
        echo snap.docker.dockerd.service
    else
        echo docker.service
    fi
}

# Sets DOCKER_ARGS, everything after the word docker.
build_docker_args() {
    local entry
    DOCKER_ARGS=(run --name "$NAME" --label "$LABEL=$NAME" --stop-timeout "${CONF[STOP_TIMEOUT]}" --log-driver local)
    # Docker from a snap cannot start containers with this option.
    if [ "${CONF[HARDENING]}" == yes ] && [ "$(docker_unit)" == docker.service ]; then
        DOCKER_ARGS+=(--security-opt no-new-privileges)
    fi
    for entry in "${LIST_PORT[@]}"; do DOCKER_ARGS+=(--publish "$entry"); done
    for entry in "${VOLUMES[@]}"; do DOCKER_ARGS+=(--volume "$entry"); done
    [ -z "$ENV_FILE" ] || DOCKER_ARGS+=(--env-file "$ENV_FILE")
    for entry in "${LIST_ENV[@]}"; do DOCKER_ARGS+=(--env "$entry"); done
    DOCKER_ARGS+=("${LIST_DOCKER_OPTION[@]}" "${CONF[IMAGE]}" "${LIST_ARGUMENT[@]}")
}

# build_compose_command <file>: sets COMPOSE, the start of every docker compose command. Paths in the file are relative to
# the folder of the original, wherever the copy is.
build_compose_command() {
    COMPOSE=("$DOCKER_BIN" compose --project-name "$NAME" --project-directory "$(dirname "$COMPOSE_FILE")" --file "$1")
    [ -z "$ENV_FILE" ] || COMPOSE+=(--env-file "$ENV_FILE")
}

render_hardening() {
    [ "${CONF[HARDENING]}" == yes ] || return 0
    printf '%s\n' NoNewPrivileges=yes PrivateTmp=yes PrivateDevices=yes ProtectSystem=strict ProtectHome=read-only \
        ProtectControlGroups=yes ProtectKernelModules=yes ProtectKernelTunables=yes LockPersonality=yes \
        RestrictNamespaces=yes RestrictSUIDSGID=yes "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK" \
        ProtectClock=yes ProtectHostname=yes ProtectKernelLogs=yes ProtectProc=invisible RestrictRealtime=yes \
        SystemCallArchitectures=native SystemCallFilter=@system-service SystemCallErrorNumber=EPERM
    # Removes the shared memory of the account at every stop. In an account that others use too, theirs would be gone.
    [ -n "${CONF[ACCOUNT]:-}" ] || echo RemoveIPC=yes
    if [ "$ACCOUNT" == root ]; then
        return 0
    elif [ "${CONF[ALLOW_LOW_PORTS]}" == yes ]; then
        echo "CapabilityBoundingSet=CAP_NET_BIND_SERVICE"
    else
        echo "CapabilityBoundingSet="
    fi
}

render_program() {
    local entry type=exec
    [ "$(systemd_version)" -ge 240 ] || type=simple
    [ "${CONF[NATIVE_SERVICE]}" == no ] || type=notify
    [ -z "$TIMER_LINES" ] || type=oneshot
    echo "Type=$type"
    echo "User=$ACCOUNT"
    echo "WorkingDirectory=$WORKING_FOLDER"
    echo "ExecStart=$(exec_line "$PROGRAM" "${LIST_ARGUMENT[@]}")"
    for entry in "${LIST_ENV[@]}"; do echo "Environment=$(unit_quote "$entry")"; done
    [ -z "$ENV_FILE" ] || echo "EnvironmentFile=$ENV_FILE"
    # /var/lib/<name>, which belongs to the account. The program finds the path in the variable STATE_DIRECTORY.
    echo "StateDirectory=$NAME"
    echo "StateDirectoryMode=0750"
    echo "UMask=0027"
    [ "${CONF[ALLOW_LOW_PORTS]}" == no ] || echo "AmbientCapabilities=CAP_NET_BIND_SERVICE"
    render_hardening
    for entry in "${WRITABLE_PATHS[@]}"; do echo "ReadWritePaths=$(unit_quote "$entry")"; done
}

render_docker() {
    local containers="'$DOCKER_BIN' ps --all --quiet --filter label=$LABEL=$NAME" stop remove
    build_docker_args
    # Found by the label and not by the name, so that a container of somebody else is never touched. The removal is a
    # step of its own, because "docker run --rm" removes a container only some time after its end, and a quick restart
    # would find the name still taken.
    stop="-$(exec_line /bin/sh -c "$containers | xargs -r '$DOCKER_BIN' stop -t ${CONF[STOP_TIMEOUT]}")"
    remove="-$(exec_line /bin/sh -c "$containers | xargs -r '$DOCKER_BIN' rm --force --volumes")"
    [ -z "$TIMER_LINES" ] || echo "Type=oneshot"
    echo "ExecStartPre=$remove"
    echo "ExecStart=$(exec_line "$DOCKER_BIN" "${DOCKER_ARGS[@]}")"
    # systemd skips ExecStop when a job runs into its time limit, so the stop is repeated here.
    echo "ExecStop=$stop"
    echo "ExecStopPost=$stop"
    echo "ExecStopPost=$remove"
}

render_compose() {
    build_compose_command "$COMPOSE_DIR/$NAME.yaml"
    echo "WorkingDirectory=$CONFIG_DIR"
    echo "ExecStart=$(exec_line "${COMPOSE[@]}" up --remove-orphans --timeout "${CONF[STOP_TIMEOUT]}")"
    echo "ExecStop=-$(exec_line "${COMPOSE[@]}" down --timeout "${CONF[STOP_TIMEOUT]}")"
    # No "down" in ExecStopPost: it would also stop the containers that work, such as a database, each time one other fails.
}

# Prints the service unit.
render_service() {
    local requires=""
    [ "$TYPE" == program ] || requires=$(docker_unit)
    echo "$MARKER"
    echo "# Source: $CONFIG_FILE"
    echo "# Runs: $RUNS"
    echo "# The next install overwrites this file. Put your own additions into: systemctl edit $NAME"
    echo "[Unit]"
    echo "Description=${CONF[DESCRIPTION]//%/%%}"
    echo "Wants=network-online.target"
    echo "After=network-online.target${requires:+ $requires}"
    [ -z "$requires" ] || echo "Requires=$requires"
    # Otherwise systemd gives up after a few quick failures and leaves the service down.
    [ -n "$TIMER_LINES" ] || echo "StartLimitIntervalSec=0"
    echo
    echo "[Service]"
    "render_$TYPE"
    echo "SyslogIdentifier=$NAME"
    # Longer than the time the application gets, so that systemd does not cut its shutdown short.
    echo "TimeoutStopSec=$((CONF[STOP_TIMEOUT] + 15))"
    if [ -n "$TIMER_LINES" ]; then
        if [ "${CONF[JOB_TIMEOUT]}" -eq 0 ]; then echo "TimeoutStartSec=infinity"; else echo "TimeoutStartSec=${CONF[JOB_TIMEOUT]}min"; fi
        return 0
    fi
    echo "Restart=always"
    echo "RestartSec=${CONF[RESTART_DELAY]}"
    echo "RestartPreventExitStatus=${CONF[NO_RESTART_EXIT_CODE]}"
    # What Java, Docker and Compose return after an ordinary stop.
    echo "SuccessExitStatus=130 143"
    echo
    echo "[Install]"
    echo "WantedBy=multi-user.target"
}

# Prints the timer unit of a scheduled job.
render_timer() {
    echo "$MARKER"
    echo "# Source: $CONFIG_FILE"
    echo "[Unit]"
    echo "Description=${CONF[DESCRIPTION]//%/%%} (${CONF[SCHEDULE]})"
    echo
    echo "[Timer]"
    echo "$TIMER_LINES"
    # The default of one minute is confusing for a job with a fixed time.
    echo "AccuracySec=1s"
    echo
    echo "[Install]"
    echo "WantedBy=timers.target"
}
