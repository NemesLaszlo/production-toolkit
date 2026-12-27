#!/usr/bin/env bash
# Runs the Linux tests in throwaway containers with their own systemd and Docker engine, so that nothing on this computer
# changes. Works with Docker Desktop too.
#   tests/linux/run-in-docker.sh [base image...]
# The default is the newest of every supported family. Older ones: ubuntu:24.04 rockylinux/rockylinux:9
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash would change the paths in the docker commands

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
if command -v cygpath > /dev/null; then REPO=$(cygpath -m "$REPO"); fi
IMAGES=(nginx:1.31-alpine nginx/nginx-unprivileged:1.31-alpine redis:8.12-alpine alpine:3.25)
PRODUCTION_IMAGES=(miniflux/miniflux:2.3.7 postgres:19.0-alpine restic/restic:0.20.0)
# Each group gets a machine of its own.
GROUPS_OF_TESTS=('program\|update' 'job_runs' 'compose\|job_example\|job_that' 'docker\|engine' 'production' 'by_hand')

[ "$#" -gt 0 ] || set -- ubuntu:26.04 debian:13 rockylinux/rockylinux:10
WORK=$(mktemp -d)
RUN="ptk-$$"
# shellcheck disable=SC2329 # the trap below calls it
cleanup() {
    docker ps -aq --filter "label=$RUN" | xargs -r docker rm -fv > /dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

for image in "${IMAGES[@]}" "${PRODUCTION_IMAGES[@]}"; do
    docker image inspect "$image" > /dev/null 2>&1 || docker pull -q "$image" > /dev/null &
done
wait

# machine <base image> <number of the group>
machine() {
    local tag name="$RUN-${1//[\/:.]/-}-$2" i images=()
    tag="ptk-test:${1//[\/:]/-}"
    docker run -d --name "$name" --label "$RUN" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec \
        -v "$REPO:/repo:ro" "$tag" > /dev/null
    for i in $(seq 60); do
        ! docker exec "$name" docker version > /dev/null 2>&1 || break
        if [ "$(docker inspect -f '{{.State.Running}}' "$name")" == false ]; then
            echo "systemd in $1 ended at once. New versions need cgroup v2, and this Docker engine has v$(docker info -f '{{.CgroupVersion}}')."
            return 1
        fi
        [ "$i" -lt 60 ] || { echo "the Docker engine in the machine does not start"; return 1; }
        sleep 1
    done
    # The tests check file modes, which a folder of Windows does not have.
    docker exec "$name" sh -c 'cp -r /repo /opt/repo && chmod -R go-w /opt/repo'
    # Elsewhere they have to be executable in Git already, or nobody can start them.
    ! command -v cygpath > /dev/null || docker exec "$name" sh -c 'cd /opt/repo && chmod +x toolkit.sh linux/*.sh by-hand/*/*.sh pipeline/*.sh tests/linux/*.sh'
    local status=0
    [ "$2" -ne 0 ] || docker exec "$name" /opt/repo/tests/linux/config.sh || status=1
    case "$2" in
        2 | 3) images=("${IMAGES[@]}") ;;
        4) images=("${PRODUCTION_IMAGES[@]}") ;;
        5) images=("${IMAGES[@]}" "${PRODUCTION_IMAGES[2]}") ;;
    esac
    [ "${#images[@]}" -eq 0 ] || docker save "${images[@]}" | docker exec -i "$name" docker load -q > /dev/null
    docker exec "$name" /opt/repo/tests/linux/services.sh "^test_\\(${GROUPS_OF_TESTS[$2]}\\)_" || status=1
    return "$status"
}

for base in "$@"; do
    docker build -q --build-arg "BASE=$base" -t "ptk-test:${base//[\/:]/-}" "$REPO/tests/linux/image" > /dev/null &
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
