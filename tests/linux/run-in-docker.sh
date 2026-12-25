#!/usr/bin/env bash
# Runs the Linux tests in throwaway containers with their own systemd and Docker engine, so that nothing on this computer
# changes. Works with Docker Desktop too.
#   tests/linux/run-in-docker.sh [base image...]
# The default is one image of every supported family. The containers are privileged: run only code that you trust.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash would change the paths in the docker commands

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
if command -v cygpath > /dev/null; then REPO=$(cygpath -m "$REPO"); fi
IMAGES=(nginx:1.30-alpine redis:8-alpine alpine:3.25)
# Each group gets a machine of its own.
GROUPS_OF_TESTS=('program\|update' 'job_runs' 'compose\|job_example\|job_that' 'docker\|engine')

[ "$#" -gt 0 ] || set -- ubuntu:24.04 debian:13 rockylinux/rockylinux:9
WORK=$(mktemp -d)
RUN="sdt-$$"
# shellcheck disable=SC2329 # the trap below calls it
cleanup() {
    docker ps -aq --filter "label=$RUN" | xargs -r docker rm -fv > /dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

for image in "${IMAGES[@]}"; do
    docker image inspect "$image" > /dev/null 2>&1 || docker pull -q "$image" > /dev/null &
done
wait

# machine <base image> <number of the group>
machine() {
    local tag name="$RUN-${1//[\/:.]/-}-$2" i
    tag="sdt-test:${1//[\/:]/-}"
    docker run -d --name "$name" --label "$RUN" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec \
        -v "$REPO:/repo:ro" "$tag" > /dev/null
    for i in $(seq 60); do
        ! docker exec "$name" docker version > /dev/null 2>&1 || break
        [ "$i" -lt 60 ] || { echo "the Docker engine in the machine does not start"; return 1; }
        sleep 1
    done
    # The tests check file modes, which a folder of Windows does not have.
    docker exec "$name" sh -c 'cp -r /repo /opt/repo && chmod -R go-w /opt/repo && chmod +x /opt/repo/linux/*.sh /opt/repo/tests/linux/*.sh'
    local status=0
    [ "$2" -ne 0 ] || docker exec "$name" /opt/repo/tests/linux/config.sh || status=1
    if [ "$2" -ge 2 ]; then docker save "${IMAGES[@]}" | docker exec -i "$name" docker load -q > /dev/null; fi
    docker exec "$name" /opt/repo/tests/linux/services.sh "^test_\\(${GROUPS_OF_TESTS[$2]}\\)_" || status=1
    return "$status"
}

for base in "$@"; do
    docker build -q --build-arg "BASE=$base" -t "sdt-test:${base//[\/:]/-}" "$REPO/tests/linux/image" > /dev/null &
done
wait

pids=()
for base in "$@"; do
    for group in "${!GROUPS_OF_TESTS[@]}"; do
        machine "$base" "$group" > "$WORK/${base//[\/:]/-}.$group" 2>&1 &
        pids+=("$!")
    done
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
for file in "$WORK"/*; do sed "s|^|$(basename "$file")  |" "$file"; done
[ "$status" -eq 0 ] && echo "All Linux tests passed." || echo "Some Linux tests failed." >&2
exit "$status"
