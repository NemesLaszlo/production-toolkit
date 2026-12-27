#!/usr/bin/env bash
# Builds an image with a fixed version, checks it with check.sh, and publishes it when you say so.
#
#   ./docker/build.sh IMAGE VERSION [options] [-- options for "docker build"]
#
#   ./docker/build.sh ghcr.io/me/my-app 1.2.3                       build and check
#   ./docker/build.sh ghcr.io/me/my-app 1.2.3 --scan --push         and scan, and publish
#
#   --context DIR          the folder of the application. Not given: the folder you are in
#   --file FILE            the Dockerfile. Not given: DIR/Dockerfile
#   --platform LIST        for example linux/amd64,linux/arm64. Not given: the one of this computer
#   --scan                 look for known security holes with Trivy, which runs in a container. One that is serious and has
#                          an update already stops here. What you accept goes to DIR/.trivyignore, with the reason
#   --push                 publish it, after everything above has passed. Sign in first: docker login ghcr.io
#   --first-push           with --push, for the very first version of a new name. Some registries, such as ghcr.io, do not say
#                          that a new name is free. They answer as if you had no rights
#   --port, --health, --data, --env, --network, --user, --tmpfs, --timeout
#                          go to the check, see: ./docker/check.sh --help
#
# A version that is in the registry already is never replaced: servers that run it would not have what its name says.
#
# Exit codes: 0 = done, 1 = the build, the check or the scan failed and nothing was published, 2 = nothing was built.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /data alone

DOCKER_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# Fixed by its digest: a scanner sees everything that is in your image. Dependabot does not look here, so raise it by hand.
TRIVY=aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36
# Keeps the list of known holes between two scans.
TRIVY_CACHE=production-toolkit-trivy

stop() { # <exit code> <what is wrong> <what helps>...
    local code=$1
    echo "ERROR: $2" >&2
    shift 2
    [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
    exit "$code"
}

# Git Bash on Windows: docker and git do not know a path such as /c/Users/me, which is also what ~ becomes.
native() { # <path>
    if [[ "$1" == /* ]] && command -v cygpath > /dev/null; then cygpath -am "$1"; else printf '%s\n' "$1"; fi
}

# What comes after "--" goes to "docker build". Some of it would lead past the check, the scan or the registry.
take_build_options() { # <option>...
    local before=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --push | --push=* | --output | --output=* | --load | --load=*)
                stop 2 "${1%%=*} would lead past the check." "The image goes into Docker here and is checked. To publish it, write --push before the two hyphens." ;;
            --tag | --tag=*) stop 2 "${1%%=*} would give the image a name that nobody has checked." "Write the name and the version first: $0 IMAGE VERSION" ;;
            --file | --file=*) stop 2 "${1%%=*} belongs before the two hyphens." "Write: $0 IMAGE VERSION --file FILE" ;;
            --platform | --platform=*) stop 2 "${1%%=*} belongs before the two hyphens." "Write: $0 IMAGE VERSION --platform LIST" ;;
            --check | --check=* | --call | --call=* | --print | --print=*)
                stop 2 "With ${1%%=*}, Docker builds nothing, and an older image would be checked." "Call it yourself: docker buildx build $1 ..." ;;
            --*) ;;
            # Short options may stand together, such as -qt
            -*) [[ ! "$1" =~ ^-[Dq]*[oft] ]] || stop 2 "$1 does not belong after the two hyphens." \
                "-t is IMAGE VERSION, -f is --file FILE before the hyphens, and -o would lead past the check." ;;
        esac
        # The file with the secret is a path of this computer.
        if [ "$before" == --secret ] || [[ "$1" == --secret=* ]]; then
            [[ ! "$1" =~ ^(.*(src|source)=)(/[^,]*)(.*)$ ]] ||
                set -- "${BASH_REMATCH[1]}$(native "${BASH_REMATCH[3]}")${BASH_REMATCH[4]}" "${@:2}"
        fi
        BUILD_OPTIONS+=("$1")
        before=$1
        shift
    done
}

# The registry is in the name, unless it is Docker Hub: me/my-app
login_command() {
    local registry=${IMAGE%%/*}
    [[ "$registry" == *[.:]* || "$registry" == localhost ]] || registry=""
    echo "docker login${registry:+ $registry}"
}

# Is this version in the registry already?
check_registry() { # <exit code when it is, or when nobody knows>
    local answer
    if answer=$(docker buildx imagetools inspect "$REFERENCE" 2>&1); then
        stop "$1" "$REFERENCE is in the registry already, and a version is never replaced." "Take the next version."
    fi
    case "$answer" in
        *"not found"* | *"manifest unknown"* | *"MANIFEST_UNKNOWN"* | *"NAME_UNKNOWN"* | *"name unknown"*) ;;
        # Registries say this about a name that is new, and also when the rights are missing. An account that may publish but not
        # read would replace a version without noticing.
        *denied* | *nauthorized* | *insufficient_scope* | *"authorization failed"* | *orbidden*)
            [ "$FIRST_PUSH" == no ] || return 0
            stop "$1" "The registry does not say whether $REFERENCE is there already: access denied." \
                "Is this the very first version of $IMAGE? Then the name is new, and this is normal. Add: --first-push" \
                "Otherwise sign in, with an account that may also read: $(login_command)" ;;
        *) stop "$1" "The registry does not answer, so it is not known whether $REFERENCE is there already." "$(tail -n 1 <<< "$answer")" ;;
    esac
}

find_commit() {
    COMMIT=$(git -C "$CONTEXT" rev-parse HEAD 2> /dev/null) || COMMIT=""
    if [ -n "$COMMIT" ] && [ -n "$(git -C "$CONTEXT" status --porcelain -- . 2> /dev/null)" ]; then
        echo "NOTE: There are changes that are not committed. Later, nobody can see what is in $VERSION." >&2
    fi
}

build() {
    local options=(--pull --file "$DOCKERFILE" --tag "$REFERENCE")
    [ -z "$PLATFORM" ] || options+=(--platform "$PLATFORM")
    # As labels for every Dockerfile, and as arguments for those that want to use them.
    options+=(--build-arg "VERSION=$VERSION" --label "org.opencontainers.image.version=$VERSION"
        --label "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)")
    [ -z "$COMMIT" ] || options+=(--build-arg "COMMIT=$COMMIT" --label "org.opencontainers.image.revision=$COMMIT")
    echo "== Building $REFERENCE"
    docker buildx build --load "${options[@]}" "${BUILD_OPTIONS[@]}" "$CONTEXT" ||
        stop 1 "The image was not built. The reason is above." \
            "When a file is not found: is it in $CONTEXT, and not in $CONTEXT/.dockerignore?"
}

scan() {
    local code=0 ignore=""
    [ ! -f "$CONTEXT/.trivyignore" ] || ignore=$(cat "$CONTEXT/.trivyignore")
    echo
    echo "== Looking for known security holes"
    # Through a pipe and not through the socket of Docker, which would give the scanner all the rights on this computer.
    docker save "$REFERENCE" | docker run --rm -i --cap-drop ALL --security-opt no-new-privileges \
        -v "$TRIVY_CACHE:/root/.cache" -e "IGNORE=$ignore" --entrypoint sh "$TRIVY" -c '
            cat > /tmp/image.tar && printf "%s\n" "$IGNORE" > /tmp/ignore &&
            trivy image --quiet --table-mode detailed --input /tmp/image.tar --ignorefile /tmp/ignore --ignore-unfixed --severity HIGH,CRITICAL --exit-code 3' || code=$?
    case "$code" in
        0) echo "No serious hole that has an update already." ;;
        3) stop 1 "The scan found serious holes that have an update already. They are in the list above." \
            "In a package of your application: update it." \
            "In the system: build without the cache, which may hold old updates: -- --no-cache. Or take a newer image in FROM." \
            "One that does not concern you: write its number (CVE-...) and the reason into $CONTEXT/.trivyignore" ;;
        *) stop 1 "The scan did not work. The reason is above." "It downloads the list of known holes from the internet." ;;
    esac
}

print_next() {
    local name=${IMAGE##*/}
    # The name of a service or a release has no other signs.
    name=${name//[._]/-}
    echo
    if [ "$PUSH" == no ]; then
        echo "$REFERENCE is ready on this computer."
        [ "$SCAN" == yes ] || echo "  Scan it:     the same command with --scan"
        echo "  Publish it:  the same command with --push"
        return
    fi
    echo "Published: $REFERENCE"
    echo "  Digest:      $(docker buildx imagetools inspect "$REFERENCE" --format '{{.Manifest.Digest}}')"
    [ "$SCAN" == yes ] || echo "  Not scanned: next time, add --scan"
    echo "Next, where it runs:"
    echo "  Linux:       sudo ./toolkit.sh update $name $VERSION"
    printf '%s\n' "  Windows:     .\toolkit.ps1 update $name $VERSION"
    echo "  Kubernetes:  ./kubernetes/deploy.sh update $name $VERSION"
    echo "The first time, it is \"new\" on a server, and \"install\" with -f values.yaml in Kubernetes."
}

main() {
    [ "$((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))" -ge 404 ] || stop 2 "This needs Bash 4.4 or later, and this is ${BASH_VERSION%%(*}." \
        "On macOS: brew install bash, and open a new terminal." \
        "On Linux: run it on a newer system, such as Ubuntu 18.04, Debian 10 or RHEL 8. A server needs only the image, not this script."
    IMAGE="" VERSION="" CONTEXT=. DOCKERFILE="" PLATFORM="" SCAN=no PUSH=no FIRST_PUSH=no BUILD_OPTIONS=()
    local check_options=() quiet=() part='[a-z0-9]+((\.|_|__|-+)[a-z0-9]+)*'
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            --scan) SCAN=yes ;;
            --push) PUSH=yes ;;
            --first-push) FIRST_PUSH=yes ;;
            --context | --file | --platform | --port | --health | --data | --env | --network | --user | --tmpfs | --timeout)
                [ "$#" -ge 2 ] || stop 2 "$1 needs a value." "See: $0 --help"
                case "$1" in
                    --context) CONTEXT=$2 ;;
                    --file) DOCKERFILE=$2 ;;
                    --platform) PLATFORM=$2 ;;
                    *) check_options+=("$1" "$2") ;;
                esac
                shift ;;
            --)
                shift
                take_build_options "$@"
                break ;;
            -*) stop 2 "Unknown option $1." "Options for \"docker build\" come after two hyphens: -- $1" ;;
            *)
                if [ -z "$IMAGE" ]; then
                    IMAGE=$1
                elif [ -z "$VERSION" ]; then
                    VERSION=$1
                else
                    stop 2 "Too much: '$1'." "See: $0 --help"
                fi ;;
        esac
        shift
    done
    [ -n "$IMAGE" ] || stop 2 "Which image?" "For example: $0 ghcr.io/me/my-app 1.2.3"
    [[ "${IMAGE##*/}" != *[:@]* ]] || stop 2 "'$IMAGE' holds a version already." "Write them apart: $0 ${IMAGE%[:@]*} 1.2.3"
    # The registry may come first, with a port. The rules are those of Docker.
    [[ "$IMAGE" =~ ^([a-zA-Z0-9.-]+(:[0-9]+)?/)?$part(/$part)*$ ]] ||
        stop 2 "'$IMAGE' is not the name of an image. It has small letters, such as ghcr.io/me/my-app."
    [[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ && "$VERSION" == *[0-9]* ]] || stop 2 "'$VERSION' is not a version such as 1.4.0"
    [ "$PUSH" == no ] || [[ "$IMAGE" == */* ]] || stop 2 "'$IMAGE' names no registry to publish to." "For example: ghcr.io/me/$IMAGE"
    [ "$FIRST_PUSH" == no ] || [ "$PUSH" == yes ] || stop 2 "--first-push only goes together with --push."
    REFERENCE=$IMAGE:$VERSION
    [ -d "$CONTEXT" ] || stop 2 "There is no folder $CONTEXT."
    DOCKERFILE=${DOCKERFILE:-$CONTEXT/Dockerfile}
    [ -f "$DOCKERFILE" ] || stop 2 "There is no $DOCKERFILE." \
        "Copy the one for your application, with its .dockerignore: cp $DOCKER_DIR/node/{Dockerfile,.dockerignore} $CONTEXT/" \
        "There are: $(cd "$DOCKER_DIR" && printf '%s ' */ | tr -d /)"
    [ -f "$CONTEXT/.dockerignore" ] || [ -f "$DOCKERFILE.dockerignore" ] ||
        echo "NOTE: Without a .dockerignore, files such as .env and the history in .git can get into the image." >&2
    CONTEXT=$(native "$CONTEXT")
    DOCKERFILE=$(native "$DOCKERFILE")
    type -P docker > /dev/null || stop 2 "Docker is not installed. See https://docs.docker.com/engine/install/"
    docker version > /dev/null 2>&1 || stop 2 "Docker does not answer. Is it running, and may this account use it?" "See: docker version"
    docker buildx version > /dev/null 2>&1 || stop 2 "docker buildx is missing. It is the package docker-buildx-plugin."
    if [[ "$PLATFORM" == *,* ]] && [[ "$(docker info --format '{{.DriverStatus}}')" != *io.containerd.snapshotter* ]]; then
        stop 2 "This Docker keeps images of one platform only." \
            "Write { \"features\": { \"containerd-snapshotter\": true } } into /etc/docker/daemon.json and restart Docker." \
            "It then shows the images from before no more, until it is switched off again."
    fi
    [ "$PUSH" == no ] || check_registry 2
    find_commit

    build
    echo
    echo "== Checking it"
    "$DOCKER_DIR/check.sh" "$REFERENCE" "${check_options[@]}" ||
        stop 1 "The image was built, but it is not ready. $([ "$PUSH" == no ] || echo "It was not published. ")What to do is above."
    [ "$SCAN" == no ] || scan
    [[ "$PLATFORM" != *,* ]] || printf '%s\n' "" "NOTE: Only the image for this computer ($(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')) was started and checked, of: $PLATFORM" \
        "  Run the same on a computer of each other kind, or try the first start there with care."
    if [ "$PUSH" == yes ]; then
        echo
        echo "== Publishing $REFERENCE"
        # Again: somebody else may have been faster.
        check_registry 1
        # The progress is for a person. In the log of a pipeline it would be thousands of lines.
        [ -t 1 ] || quiet=(--quiet)
        docker push "${quiet[@]}" "$REFERENCE" || stop 1 "The image was not published. The reason is above." "Sign in with: $(login_command)"
    fi
    print_next
}

main "$@"
