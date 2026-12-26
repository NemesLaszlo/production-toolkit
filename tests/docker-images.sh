#!/usr/bin/env bash
# Builds every Dockerfile in docker/ with the small application in tests/docker/, starts the image the strict way, writes data
# and stops it. Then docker/check.sh has to find what is wrong with bad images and to clean up after itself, and docker/build.sh
# has to scan, to publish to a registry, which runs here for the test, and to refuse what it should.
# Usage:  bash tests/docker-images.sh                  everything, or only the parts you name: dotnet node python java static
#                                                       bad options history interrupted ignore refusals paths bash registry
#                                                       scan publish
# Needs Docker, curl and the internet. It removes the containers, images and volumes it has created, and nothing else.
# shellcheck disable=SC2329  # the functions are called by name, "test_$part", and by the trap
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /data alone

prefix=toolkit-test-$$
version=1.0.0
registry=$prefix-registry
work=$(mktemp -d)
# Git Bash on Windows: docker does not know the path /tmp.
if command -v cygpath > /dev/null; then work=$(cygpath -m "$work"); fi
applications=(dotnet node python java static)
parts=("$@")
[ "$#" -gt 0 ] || parts=("${applications[@]}" bad options history interrupted ignore refusals paths bash registry scan publish)

cleanup() {
    local part file images=("$prefix/bad:latest" "$prefix/simple:$version" "$prefix/scan:$version" "$prefix/scan-old:$version"
        "$prefix/history:$version" "$prefix/paths:$version" "$prefix/interrupted:$version" "ghcr.io/$prefix/registry:$version")
    for part in "${applications[@]}"; do images+=("$prefix/$part:$version"); done
    [ ! -f "$work/published" ] || images+=("$(cat "$work/published")")
    # When check.sh has left something behind, which is an error, it does not stay either.
    for part in $(for file in "$work/docker-calls"*; do [ ! -f "$file" ] || left_over "$file"; done); do
        docker rm -fv "$part" > /dev/null 2>&1 || true
        docker volume rm -f "$part" > /dev/null 2>&1 || true
    done
    [ "$had_trivy" = yes ] || docker volume rm -f production-toolkit-trivy > /dev/null 2>&1 || true
    docker rm -fv "$registry" "$prefix-peer" "${applications[@]/#/$prefix-}" > /dev/null 2>&1 || true
    docker volume rm -f "${applications[@]/#/$prefix-}" > /dev/null 2>&1 || true
    docker network rm "$prefix-net" > /dev/null 2>&1 || true
    docker rmi -f "${images[@]}" > /dev/null 2>&1 || true
    rm -rf "$work"
}
had_trivy=no
! docker volume inspect production-toolkit-trivy > /dev/null 2>&1 || had_trivy=yes
trap cleanup EXIT

# In front of the real Docker: writes down every call, and plays a registry, an old builder or a slow computer when a test says so.
mkdir "$work/bin"
REAL_DOCKER=$(type -P docker)
export REAL_DOCKER DOCKER_CALLS="$work/docker-calls"
cat > "$work/bin/docker" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_CALLS"
if [ -n "${FAKE_REGISTRY:-}" ]; then
    printf '%s\n' "$*" >> "$FAKE_REGISTRY/calls"
    case "$*" in
        "buildx imagetools inspect"*--format*) echo sha256:0123; exit 0 ;;
        "buildx imagetools inspect"*)
            # One answer in each line. The last one stays.
            answer=$(head -n 1 "$FAKE_REGISTRY/answers")
            [ "$(wc -l < "$FAKE_REGISTRY/answers")" -le 1 ] || sed -i.bak 1d "$FAKE_REGISTRY/answers"
            [ "$answer" != "it is there" ] || exit 0
            echo "ERROR: $answer" >&2
            exit 1 ;;
        "push "*) exit 0 ;;
        "info --format {{.DriverStatus}}") echo "[[driver-type io.containerd.snapshotter.v1]]"; exit 0 ;;
        # Not every computer can build for others. What build.sh says about it is the same.
        "buildx build "*" --platform "*)
            options=()
            while [ "$#" -gt 0 ]; do
                if [ "$1" = --platform ]; then shift; else options+=("$1"); fi
                shift
            done
            set -- "${options[@]}" ;;
    esac
fi
case "$*" in
    "history "*) [ -z "${FAKE_HISTORY:-}" ] || { cat "$FAKE_HISTORY"; exit 0; } ;;
esac
if [ -n "${FAKE_SLOW:-}" ] && [[ "$*" =~ ^run\ .*--name\ image-check-[0-9-]+-read-only\  ]]; then sleep 4; fi
# The real one listens to Ctrl+C, also when whoever started it does not.
if [ -n "${FAKE_SLOW:-}" ] && [[ "$*" == "rm -fv image-check-"* ]]; then env --default-signal=INT sleep 3 || exit 130; fi
exec "$REAL_DOCKER" "$@"
EOF
chmod +x "$work/bin/docker"
PATH=$(cd "$work/bin" && pwd):$PATH

# The containers and volumes that check.sh has created, by the calls it has made, and that are still there
left_over() { # <file with the calls>
    { docker ps -a --format '{{.Names}}'; docker volume ls -q; } |
        grep -Fx -f <(grep -oE 'image-check-[0-9]+-[0-9]+-[a-z-]+' "$1" | sort -u) | sort -u | paste -sd ' ' - || true
}

ok() { echo "ok    $1"; }
expect() { # <description> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else echo "FAIL  $1: expected '$2', got '$3'"; return 1; fi
}
# output_of <description> <exit code> <command>...    puts what it says into $output
output_of() {
    local description=$1 code=$2 status=0
    shift 2
    output=$("$@" 2>&1) || status=$?
    if [ "$status" -ne "$code" ]; then echo "FAIL  $description: exit code $status, output: $output"; return 1; fi
    ok "$description"
}
contains() { # <description> <part of $output>...
    local description=$1 part
    shift
    for part in "$@"; do
        [[ "$output" == *"$part"* ]] || { echo "FAIL  $description: not found: $part, output: $output"; return 1; }
    done
    ok "$description"
}

# The Dockerfile and the application together, as somebody has them after copying the folder.
prepare() { # <folder in docker/>
    mkdir -p "$work/$1"
    cp -R "docker/$1/." "tests/docker/$1/." "$work/$1/"
}

contains_not() { # <description> <part that $output must not have>
    if [[ "$output" != *"$2"* ]]; then ok "$1"; else echo "FAIL  $1: found: $2, output: $output"; return 1; fi
}

# A small image that passes, for tests that look at one point. It needs nothing that gets old.
simple() { # <folder>
    mkdir -p "$1"
    echo .git > "$1/.dockerignore"
    cat > "$1/start.sh" << 'EOF'
echo "it starts"
if [ -n "$NEEDS_PASSWORD" ] && [ -z "$PASSWORD" ]; then exit 3; fi
if [ -n "$PEER" ]; then wget -q -T 5 -O /dev/null "http://$PEER:8080/health" || exit 4; fi
trap 'exit 0' TERM
httpd -f -p 8080 -h /www &
wait
EOF
    cat > "$1/Dockerfile" << 'EOF'
FROM busybox:1.38.0
COPY start.sh /
RUN mkdir -p /www /own /group /root-group /other && echo ok > /www/health \
    && chown 10001:20001 /own && chown 0:20001 /group && chown 10002:20002 /other && chmod 775 /group /root-group
USER 10001:20001
EXPOSE 8080
HEALTHCHECK CMD [ "$SICK" != yes ] && wget -q -O /dev/null http://127.0.0.1:8080/health
ENTRYPOINT ["sh", "/start.sh"]
EOF
}

strict() { # <application> <docker option>...    starts it, and sets $address
    local name=$prefix-$1 image=$prefix/$1:$version
    shift
    docker run -d --name "$name" --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
        -p 127.0.0.1::8080 "$@" "$image" > /dev/null
    address=http://$(docker port "$name" 8080/tcp | head -n 1)
    for _ in {1..60}; do
        ! curl --noproxy "*" -fs "$address/health" > /dev/null || return 0
        sleep 0.5
    done
    docker logs "$name"
    return 1
}
page() { curl --noproxy '*' -s "$@"; }

test_application() { # <application>
    local output address code
    prepare "$1"
    output_of "$1: the Dockerfile builds, and the image passes the check" 0 \
        ./docker/build.sh "$prefix/$1" "$version" --context "$work/$1"
    contains "$1: nothing to fix and nothing to look at" "Nothing to fix. "
    expect "$1: the label says the version" "$version" \
        "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$prefix/$1:$version")"
    if [ "$1" = static ]; then
        strict static
        expect "static: serves the page" 200 "$(page -o /dev/null -w '%{http_code}' "$address/")"
        expect "static: an address of the application leads to the page" "$(page "$address/")" "$(page "$address/orders/12")"
        expect "static: a missing file is an error and not the page" 404 "$(page -o /dev/null -w '%{http_code}' "$address/assets/old.js")"
        output=$(page -i "$address/assets/app-1a2b3c.js" | tr -d '\r')
        contains "static: a file with a hash stays in the browser, with all headers" "immutable" "X-Content-Type-Options: nosniff"
    else
        strict "$1" -v "$prefix-$1:/data"
        expect "$1: writes to /data" written "$(page "$address/write")"
    fi
    # Docker kills what still runs after these 8 seconds, and then the exit code is 137. A clock here would also measure how busy
    # this computer is.
    docker stop -t 8 "$prefix-$1" > /dev/null
    code=$(docker container inspect -f '{{.State.ExitCode}}' "$prefix-$1")
    expect "$1: ends when it is asked to, in less than 8 seconds (exit code $code)" yes "$([[ "$code" =~ ^(0|143)$ ]] && echo yes)"
}
for application in "${applications[@]}"; do eval "test_$application() { test_application $application; }"; done

test_bad() {
    local output image=$prefix/bad:latest
    docker build -q -t "$image" --build-arg NPM_TOKEN=secret-value tests/docker/bad > /dev/null 2>&1
    output_of "check.sh: a bad image ends with 1" 1 ./docker/check.sh "$image" --health /health.txt
    contains "check.sh: finds the tag" "FIX  The tag 'latest' does not name a version"
    contains "check.sh: finds root" "FIX  The image starts as root"
    contains "check.sh: finds secrets in variables and build arguments" "look like secrets: DATABASE_PASSWORD" "of the image: NPM_TOKEN"
    expect "check.sh: shows no value of a secret" "" "$(grep -o 'secret-value' <<< "$output" || true)"
    contains "check.sh: finds the read-only file system, and the folder" "because its file system is read-only" "It writes to /var/cache/app" \
        "--tmpfs /var/cache/app:mode=1777"
    contains "check.sh: finds that there is no HEALTHCHECK" "FIX  The image has no HEALTHCHECK"
    contains "check.sh: finds the shell that does not pass on the signal" "FIX  It does not end on SIGTERM" 'ENTRYPOINT ["my-app"'

    # With the folder, it starts. What is left is what only a new image can repair.
    output_of "check.sh: takes the folder" 1 ./docker/check.sh "$image" --health /health.txt --tmpfs /var/cache/app:mode=1777
    contains "check.sh: and then it starts" "ok   It starts with a read-only file system"
    output_of "check.sh: a wrong address" 1 ./docker/check.sh "$image" --health /nope --tmpfs /var/cache/app:mode=1777
    contains "check.sh: is named" "FIX  /nope does not exist (404)"
    output_of "check.sh: a wrong port" 1 ./docker/check.sh "$image" --port 9999 --timeout 3 --tmpfs /var/cache/app:mode=1777
    contains "check.sh: is named, with the port of the image" "Nothing answers on port 9999" "The image names: 8080/tcp"
}

test_options() {
    local output image=$prefix/simple:$version check=./docker/check.sh
    simple "$work/simple"
    docker build -q -t "$image" "$work/simple" > /dev/null 2>&1

    output_of "check.sh: --data with a folder of its own" 0 "$check" "$image" --data /own
    contains "check.sh: may write there" "ok   It may write to /own"
    output_of "check.sh: --data with a folder that its group may write" 0 "$check" "$image" --data /group
    contains "check.sh: may write there" "ok   It may write to /group"
    output_of "check.sh: --data with a folder of somebody else" 1 "$check" "$image" --data /other
    contains "check.sh: finds the owner, and says what to do" "FIX  /other belongs to the user 10002, and the application runs as 10001" \
        "install -d -o 10001 -g 10001 /other"
    output_of "check.sh: --data with a folder of another group" 1 "$check" "$image" --data /root-group
    contains "check.sh: finds it" "FIX  /root-group belongs to the user 0"
    output_of "check.sh: --user with a number that the image does not know" 0 "$check" "$image" --user 10003 --data /root-group
    contains "check.sh: is in the group of root, as Docker does it" "With --user, it starts as the user 10003" "ok   It may write to /root-group"

    output_of "check.sh: a variable is missing" 1 "$check" "$image" --env NEEDS_PASSWORD=yes
    contains "check.sh: says that it ended, and what is often missing" "it ended with exit code 3" "--env NAME=value"
    PASSWORD=from-the-shell output_of "check.sh: --env with a name takes the value from the shell" 0 \
        "$check" "$image" --env NEEDS_PASSWORD=yes --env PASSWORD
    output_of "check.sh: a HEALTHCHECK that fails" 1 "$check" "$image" --env SICK=yes
    contains "check.sh: finds it" "FIX  Its HEALTHCHECK says unhealthy, although it runs"

    docker network create "$prefix-net" > /dev/null
    docker run -d --name "$prefix-peer" --network "$prefix-net" "$image" > /dev/null
    output_of "check.sh: --network lets it reach its neighbor" 0 "$check" "$image" --env "PEER=$prefix-peer" --network "$prefix-net"
    output_of "check.sh: without it, there is none" 1 "$check" "$image" --env "PEER=$prefix-peer"

    output_of "check.sh: the id of an image" 1 "$check" "$(docker image inspect -f '{{.Id}}' "$image")"
    contains "check.sh: is no version" "names no version"
}

# Every way in which a build argument is written into the history, by the old and the new builder
test_history() {
    local output image=$prefix/history:$version
    simple "$work/history"
    docker build -q -t "$image" "$work/history" > /dev/null 2>&1
    cat > "$work/history.txt" << 'EOF'
ENTRYPOINT ["sh" "/start.sh"]
RUN |1 SHELL_TOKEN=secret-value /bin/sh -c npm ci # buildkit
RUN |1 PROGRAM_TOKEN=secret-value npm ci # buildkit
RUN |2 GREETING=hello to all BASH_TOKEN=secret-value /usr/bin/env bash -c make # buildkit
|1 OLD_TOKEN=secret-value /bin/sh -c npm ci
/bin/sh -c #(nop)  ARG OLD_ARG_TOKEN=secret-value
ARG ARG_TOKEN=secret-value
ARG QUOTED_TOKEN="secret-value"
ARG FIRST=1 SECOND_TOKEN=secret-value
ARG EMPTY_TOKEN
RUN |1 VERSION=1.0 /bin/sh -c FROM_MOUNT_TOKEN=$(cat /run/secrets/token) npm ci # buildkit
RUN /bin/sh -c OTHER_MOUNT_TOKEN=$(cat /run/secrets/token) npm ci # buildkit
EOF
    FAKE_HISTORY=$work/history.txt output_of "check.sh: build arguments that look like secrets" 1 ./docker/check.sh "$image"
    contains "check.sh: are found in every form" \
        "of the image: ARG_TOKEN BASH_TOKEN OLD_ARG_TOKEN OLD_TOKEN PROGRAM_TOKEN QUOTED_TOKEN SECOND_TOKEN SHELL_TOKEN"$'\n'
    contains_not "check.sh: and their values are not shown" "secret-value"
    docker rmi -f "$image" > /dev/null
}

# Ctrl+C while Docker creates a container: it must not appear after everything was removed. And once more during the removal.
test_interrupted() {
    local pid status=0 image=$prefix/interrupted:$version
    docker build -q -t "$image" tests/docker/bad > /dev/null 2>&1
    export FAKE_SLOW=yes DOCKER_CALLS=$work/docker-calls-interrupted
    set -m
    # This part runs in the background, where Bash ignores Ctrl+C, and so would everything that it starts.
    env --default-signal=INT ./docker/check.sh "$image" --health /health.txt > "$work/interrupted.txt" 2>&1 < /dev/null &
    pid=$!
    set +m
    for _ in {1..600}; do ! grep -qE '^run .*--name image-check-[0-9-]+-read-only ' "$DOCKER_CALLS" 2> /dev/null || break; sleep 0.1; done
    kill -INT -- "-$pid"
    for _ in {1..300}; do ! grep -q '^rm -fv image-check-' "$DOCKER_CALLS" || break; sleep 0.1; done
    sleep 0.5
    kill -INT -- "-$pid"
    wait "$pid" || status=$?
    expect "check.sh: Ctrl+C ends it with 2" 2 "$status"
    # Longer than Docker needs in this test
    sleep 5
    expect "check.sh: Ctrl+C, also twice, leaves no container and no volume behind" "" "$(left_over "$DOCKER_CALLS")"
    docker rmi -f "$image" > /dev/null
}

# What gets into the build: no file with a secret, and everything that a normal build needs.
test_ignore() {
    local folder file output secrets=(.env .env.local config/.env.staging my.env .netrc home/.netrc .npmrc web/.npmrc .pypirc keys/app.p12 app.pfx
        tls/app.pem tls/app.key credentials.json gcp/credentials-prod.json data/app.sqlite3 .git/config)
    for folder in "${applications[@]}"; do
        mkdir -p "$work/ignore/$folder"
        cp "docker/$folder/.dockerignore" "$work/ignore/$folder/"
        printf '%s\n' '!certs/company-ca.pem' >> "$work/ignore/$folder/.dockerignore"
        for file in "${secrets[@]}" .env.production certs/company-ca.pem src/environment.js credentials.js package.json; do
            mkdir -p "$(dirname "$work/ignore/$folder/$file")"
            echo x > "$work/ignore/$folder/$file"
        done
        printf 'FROM scratch\nCOPY . /\n' > "$work/ignore.Dockerfile"
        docker buildx build -q -f "$work/ignore.Dockerfile" --output "type=local,dest=$work/ignored/$folder" "$work/ignore/$folder" > /dev/null
        output=$(cd "$work/ignored/$folder" && find . -type f | sort | paste -sd ' ' -)
        file=""
        [ "$folder" != static ] || file="./.env.production "
        expect "$folder: only what belongs into the build gets there" \
            "$file./certs/company-ca.pem ./credentials.js ./package.json ./src/environment.js" "$output"
    done
}

# What build.sh makes of the answers of a registry
test_registry() {
    local output image=ghcr.io/$prefix/registry context=$work/registry
    simple "$context"
    export FAKE_REGISTRY=$work/fake-registry
    mkdir "$FAKE_REGISTRY"
    publish() { # <description> <exit code> <image> <answer of the registry, and the next one> <option>...
        local description=$1 code=$2 name=$3
        printf '%b\n' "$4" > "$FAKE_REGISTRY/answers"
        : > "$FAKE_REGISTRY/calls"
        shift 4
        output_of "build.sh: $description" "$code" ./docker/build.sh "$name" "$version" --context "$context" --push "$@"
    }
    did() { # <description> <yes or no> <beginning of a call>
        expect "build.sh: $1" "$2" "$(grep -q "^$3" "$FAKE_REGISTRY/calls" && echo yes || echo no)"
    }
    publish "a registry that denies the answer stops it" 2 "$image" "denied: requested access to the resource is denied"
    contains "build.sh: and says what to do" "Add: --first-push" "docker login ghcr.io"
    did "and nothing was built" no "buildx build"
    publish "the first version of a new name" 0 "$image" "denied: requested access to the resource is denied" --first-push
    did "is published" yes "push "
    publish "--first-push does not replace a version" 2 "$image" "it is there" --first-push
    did "and nothing was published" no "push "
    publish "somebody else was faster" 1 "$image" "manifest unknown: not found\nit is there"
    contains "build.sh: and says so" "is in the registry already, and a version is never replaced"
    did "and nothing was published" no "push "
    publish "the registry is gone when it is time to publish" 1 "$image" "manifest unknown: not found\ndial tcp: i/o timeout"
    contains "build.sh: and says so" "The registry does not answer" "i/o timeout"
    did "and nothing was published" no "push "
    publish "an image on Docker Hub" 2 "$prefix/registry" "denied: requested access to the resource is denied"
    expect "build.sh: needs no address to sign in" "docker login" "$(tail -n 1 <<< "$output" | sed 's/.*read: //')"
    publish "an image for two kinds of computers" 0 "$image" "not found" --platform linux/amd64,linux/arm64
    contains "build.sh: says that only one was checked" "Only the image for this computer (linux/" "of: linux/amd64,linux/arm64"
    output_of "build.sh: refuses --first-push alone" 2 ./docker/build.sh "$image" "$version" --context "$context" --first-push
    docker rmi -f "$image:$version" > /dev/null
}

test_scan() {
    local output
    export FAKE_REGISTRY=$work/fake-scan
    mkdir "$FAKE_REGISTRY"
    echo "not found" > "$FAKE_REGISTRY/answers"
    simple "$work/scan"
    output_of "build.sh: --scan lets a good image pass" 0 ./docker/build.sh "$prefix/scan" "$version" --context "$work/scan" --scan --push
    contains "build.sh: and publishes it" "No serious hole that has an update already." "Published: $prefix/scan:$version"

    # This name gets no updates any more, so its holes stay.
    simple "$work/scan-old"
    printf 'FROM nginxinc/nginx-unprivileged:1.30.6-alpine3.24\nUSER 101\nHEALTHCHECK CMD wget -q -O /dev/null http://127.0.0.1:8080/\n' > "$work/scan-old/Dockerfile"
    : > "$FAKE_REGISTRY/calls"
    output_of "build.sh: --scan stops an old image" 1 ./docker/build.sh "$prefix/scan-old" "$version" --context "$work/scan-old" --health / --scan --push
    contains "build.sh: because of its holes" "CVE-" "The scan found serious holes that have an update already"
    expect "build.sh: and nothing was published" "" "$(grep '^push ' "$FAKE_REGISTRY/calls" || true)"
}

test_refusals() {
    local output argument
    for argument in latest '1.0;id' .1 whoami; do
        output_of "build.sh: refuses the version $argument" 2 ./docker/build.sh ghcr.io/me/my-app "$argument"
    done
    output_of "build.sh: refuses a version in the name" 2 ./docker/build.sh ghcr.io/me/my-app:1.0.0 1.0.0
    contains "build.sh: and says how to write it" "ghcr.io/me/my-app 1.2.3"
    output_of "build.sh: refuses to publish without a registry" 2 ./docker/build.sh my-app 1.0.0 --push
    output_of "build.sh: refuses a folder without a Dockerfile" 2 ./docker/build.sh my-app 1.0.0 --context docs
    contains "build.sh: and says where they are" "dotnet java node python static"
    output_of "build.sh: refuses an unknown option" 2 ./docker/build.sh my-app 1.0.0 --no-cache
    contains "build.sh: and says where it belongs" "-- --no-cache"
    for argument in My_App my-app- me//my-app 'my app' ghcr.io:x/my-app; do
        output_of "build.sh: refuses the name $argument" 2 ./docker/build.sh "$argument" 1.0.0
        contains "build.sh: and says why" "is not the name of an image"
    done
    for argument in my_app my-app my__app me/my_app my_team/my.app localhost:5000/my_app ghcr.io/my-team/my_app; do
        output_of "build.sh: takes the name $argument" 2 ./docker/build.sh "$argument" 1.0.0 --context "$work/nowhere"
        contains "build.sh: and goes on to the folder" "There is no folder"
    done
    # They would publish without the check, or check another image than the one that was built.
    for argument in --push --push=true "--output type=registry" --output=type=registry "-o type=registry" -otype=registry --load=false \
        "--tag ghcr.io/me/other:1.0.0" --tag=other "-t other" -tother "-qt other" "--file other" --file=other "-f other" --platform=linux/arm64 \
        --check --call=outline; do
        # shellcheck disable=SC2086 # two words
        output_of "build.sh: refuses $argument after the hyphens" 2 ./docker/build.sh my-app 1.0.0 --context "$work/nowhere" -- $argument
        contains_not "build.sh: before anything else" "There is no folder"
    done
    output_of "build.sh: takes other options there" 2 ./docker/build.sh my-app 1.0.0 --context "$work/nowhere" -- --no-cache -q --build-arg A=-t --target build
    contains "build.sh: and goes on to the folder" "There is no folder"
    output_of "check.sh: refuses to run without an image" 2 ./docker/check.sh
    output_of "check.sh: an image that does not exist cannot be checked" 2 ./docker/check.sh "localhost:9/$prefix:1.0.0"
}

# Git Bash gives a path such as /c/Users/me/my-app, which docker.exe and git.exe do not know. Elsewhere, a small cygpath plays it,
# with a path that is written differently and still works.
test_paths() {
    local output folder=$work/paths secret=$work/paths.secret image=$prefix/paths commit wanted='[A-Z]:/'
    if command -v cygpath > /dev/null; then
        folder=$(cygpath -u "$folder") secret=$(cygpath -u "$secret")
    else
        mkdir "$work/cygpath"
        printf '#!/usr/bin/env bash\necho "/${@: -1}"\n' > "$work/cygpath/cygpath"
        chmod +x "$work/cygpath/cygpath"
        PATH=$work/cygpath:$PATH wanted=//
    fi
    simple "$folder"
    echo value > "$secret"
    git -C "$work/paths" init -q
    git -C "$work/paths" -c core.autocrlf=false add .
    git -C "$work/paths" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false commit -q -m test
    commit=$(git -C "$work/paths" rev-parse HEAD)
    output_of "build.sh: builds with paths as Git Bash writes them" 0 ./docker/build.sh "$image" "$version" \
        --context "$folder" --file "$folder/Dockerfile" -- --secret "id=a,src=$secret"
    expect "build.sh: and gives Docker paths that it knows on Windows" yes \
        "$(grep -qE "^buildx build .* --file ${wanted}.*/Dockerfile .* --secret id=a,src=${wanted}[^ ]* ${wanted}[^ ]*/paths\$" "$DOCKER_CALLS" && echo yes)"
    expect "build.sh: git finds the commit" "$commit" \
        "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image:$version")"
    docker rmi -f "$image:$version" > /dev/null
}

# macOS has Bash 3.2, and RHEL 8 has 4.4. Dependabot proposes nothing for a tag that names the version of the system.
test_bash() {
    local output script toolkit
    # Git Bash: with a drive letter
    toolkit=$(pwd -W 2> /dev/null || pwd)
    for script in docker/build.sh docker/check.sh kubernetes/deploy.sh; do
        output_of "$script: refuses Bash 3.2" 2 docker run --rm -v "$toolkit:/toolkit:ro" -w /toolkit bash:3.2 bash "$script"
        contains "$script: and says what helps" "needs Bash 4.4 or later, and this is 3.2" "brew install bash" "On Linux:"
        output_of "$script: runs with Bash 4.4" 2 docker run --rm -v "$toolkit:/toolkit:ro" -w /toolkit bash:4.4 bash "$script"
        contains_not "$script: which is enough" "needs Bash"
    done
    expect "no base image names a version of Alpine" "" "$(grep -hE '^FROM .*-alpine[0-9]' docker/*/Dockerfile || true)"
}

test_publish() {
    local output image digest
    if [ "$(docker info --format '{{.OperatingSystem}}')" = "Docker Desktop" ]; then
        echo "NOTE: publishing is not tested here. Docker Desktop cannot reach a registry on this computer. The pipeline tests it."
        return
    fi
    docker run -d --name "$registry" -p 127.0.0.1::5000 registry:3.1.5 > /dev/null
    image=$(docker port "$registry" 5000/tcp | head -n 1)/my-app
    echo "$image:$version" > "$work/published"
    mkdir "$work/publish"
    printf 'FROM nginx/nginx-unprivileged:1.31-alpine\nUSER 101\nHEALTHCHECK CMD wget -q -O /dev/null http://127.0.0.1:8080/\n' > "$work/publish/Dockerfile"

    output_of "build.sh: does not publish what the check refuses" 1 ./docker/build.sh "$image" "$version" --context "$work/publish" --push
    contains "build.sh: and says so" "It was not published" "/health does not exist (404)"
    output_of "build.sh: nothing is in the registry" 1 docker buildx imagetools inspect "$image:$version"
    output_of "build.sh: publishes" 0 ./docker/build.sh "$image" "$version" --context "$work/publish" --health / --push
    digest=$(docker buildx imagetools inspect "$image:$version" --format '{{.Manifest.Digest}}')
    contains "build.sh: shows the digest, and the next command for each target" "$digest" "./toolkit.sh update my-app $version" \
        "./kubernetes/deploy.sh update my-app $version"
    output_of "build.sh: never replaces a version" 2 ./docker/build.sh "$image" "$version" --context "$work/publish" --health / --push
    contains "build.sh: and says so" "is in the registry already"
    expect "build.sh: the first one is still there" "$digest" "$(docker buildx imagetools inspect "$image:$version" --format '{{.Manifest.Digest}}')"
}

# They do not depend on each other. "set -e" does not work inside "if" or "||", so each part gets its own shell.
pids=()
for part in "${parts[@]}"; do
    (set -e; "test_$part") > "$work/$part.log" 2>&1 &
    pids+=($!)
done
status=0
for i in "${!parts[@]}"; do
    if ! wait "${pids[$i]}"; then
        status=1
        echo "FAIL  ${parts[$i]}: stopped after the lines above" >> "$work/${parts[$i]}.log"
    fi
    cat "$work/${parts[$i]}.log"
done

left=$(left_over "$DOCKER_CALLS")
if [ -z "$left" ]; then
    echo "ok    check.sh leaves no container and no volume behind"
else
    echo "FAIL  check.sh leaves no container and no volume behind: $left"
fi | tee "$work/left.log"
[ -z "$left" ] || status=1
echo "$(cat "$work"/*.log | grep -c '^ok') passed, $(cat "$work"/*.log | grep -c '^FAIL' || true) failed"
exit "$status"
