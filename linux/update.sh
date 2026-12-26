#!/usr/bin/env bash
# Puts another version of a service into operation: writes the version into service.conf or the Compose file, and installs.
# When that does not work, the files name the old version again, which install.sh has put back.
#
#   sudo ./update.sh [--config FILE] --version 1.4.0
#   sudo ./update.sh [--config FILE] --version 1.4.0 --image ghcr.io/me/my-app    a Compose file with several images
#   sudo ./update.sh [--config FILE] --version 1.4.0 --before TEXT                the text in front of the version
#
# To go back later, name the old version. The data does not go back with it.
#
# Exit codes: 0 = done, 1 = the new version did not come up, the old one runs, 2 = a check failed and nothing was changed.
set -euo pipefail

TOOLKIT_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)
# shellcheck source=linux/lib/common.sh
. "$TOOLKIT_DIR/lib/common.sh"
# shellcheck source=linux/lib/config.sh
. "$TOOLKIT_DIR/lib/config.sh"

# Sets BEFORE, the text in front of the version, from the settings.
find_before() {
    local image images
    case "$1" in
        docker)
            [ -n "${CONF[IMAGE]:-}" ] || fail "TYPE=docker needs IMAGE."
            BEFORE="$(image_name "${CONF[IMAGE]}"):" ;;
        compose)
            mapfile -t images < <(compose_images "$COMPOSE_FILE" | while read -r image; do image_name "$image"; done | sort -u)
            [ "${#images[@]}" -gt 0 ] || fail "$COMPOSE_FILE names no image, so there is no version to change."
            [ "${#images[@]}" -eq 1 ] || fail "$COMPOSE_FILE names several images. Which one gets the new version?" \
                "Add one of these to the command:" "${images[@]/#/  --image }"
            BEFORE="${images[0]}:" ;;
        *) BEFORE=releases/ ;;
    esac
}

main() {
    local config=./service.conf version="" file file_type i escaped left address numbers old found="" wrong=() others=()
    # What counts as a version in the files: the same as below, with a digit in it
    local number='([0-9]|[A-Za-z][A-Za-z._-]*[0-9])[0-9A-Za-z._-]*'
    # Separates the parts of a sed command. No line of the files can hold it.
    local s=$'\001'
    # "releases/app-1.0.0.jar" is a file and no version. A folder for each version is what makes the way back possible.
    file_type='[^[:space:]/]*\.(jar|war|dll|exe|js|mjs|cjs|py|sh|php|rb|zip|tar|gz|tgz)([^[:alnum:]]|$)'
    local bom=$'\xef\xbb\xbf' kind=other
    BEFORE=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --config | --version | --before | --image)
                [ "$#" -ge 2 ] || fail "$1 needs a value."
                case "$1" in
                    --config) config="$2" ;;
                    --version) version="$2" ;;
                    --before) BEFORE="$2" kind=text ;;
                    --image) BEFORE="${2%:}:" ;;
                esac
                shift ;;
            -h | --help)
                sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"
                exit 0 ;;
            *) fail "Unknown option $1." "See: $0 --help" ;;
        esac
        shift
    done
    # A pipeline hands over what somebody has sent, so nothing but a version gets past this line. "latest" has no digit.
    [[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z._-]{0,127}$ && "$version" == *[0-9]* ]] || fail "'$version' is not a version such as 1.4.0"
    need_root
    read_config "$config"
    require_name "${CONF[NAME]:-}"
    # Two at the same time would get in each other's way.
    take_lock "${CONF[NAME]}.update" || fail "another deployment runs at the moment"

    files=("$CONFIG_FILE")
    if [ "${CONF[TYPE]:-}" == compose ]; then
        COMPOSE_FILE=$(resolve_path "${CONF[COMPOSE_FILE]:-compose.yaml}")
        [ -f "$COMPOSE_FILE" ] || fail "COMPOSE_FILE $COMPOSE_FILE does not exist."
        files+=("$COMPOSE_FILE")
    fi
    [ -n "$BEFORE" ] || find_before "${CONF[TYPE]:-}"

    # shellcheck disable=SC2001 # the built-in replacement cannot put a backslash in front of what it found
    escaped=$(sed 's/[][\.*^$+?(){}|]/\\&/g' <<< "$BEFORE")
    # What stands in front must not be the end of a longer name: nginx: is not in me/nginx:
    left='(^|[^[:alnum:]_.-])'
    [[ "$BEFORE" != *: ]] || left='(^|[^[:alnum:]_./:-])'
    # Somebody has written it down, and knows where it stands.
    [ "$kind" != text ] || left='()'
    # Which lines count: only those that say what runs, and with which settings. nginx: can also be the name of a service or a volume, and a value in ENV
    # that contains releases/ means something else. For a text that somebody has given, every line that is no comment.
    if [ "$kind" == text ]; then
        address="/^($bom)?[[:space:]]*#/!"
    elif [[ "$BEFORE" == *: ]]; then
        address="/^($bom)?[[:space:]]*((-[[:space:]]+)?[\"']?image[\"']?[[:space:]]*:|(LINUX_)?IMAGE[[:space:]]*=)/"
    else
        address="/^($bom)?[[:space:]]*(LINUX_|WINDOWS_)?(COMMAND|ARGUMENT|WORKING_FOLDER|SITE_FOLDER|ENV_FILE)[[:space:]]*=/"
    fi
    for file in "${files[@]}"; do
        found+=$(sed -nE "$address{\\$s$left$escaped${s}p}" "$file")
        # Every place needs a plain version. In 1.4.0@sha256:... or \${TAG}, nothing or only a part would be replaced, and the
        # old version would be installed again without an error. This takes the good ones away and looks what is left.
        numbers=$(sed -E ":a; s$s$left$escaped$number([^[:alnum:]_.+@-]|\$)$s\1\3$s; ta" "$file" | sed -nE "$address{\\$s$left$escaped$s=}" | paste -sd,)
        [ "$BEFORE" != releases/ ] || numbers=${numbers:-$(sed -nE "$address{\\$s$left$escaped$file_type$s=}" "$file" | paste -sd,)}
        [ -z "$numbers" ] || wrong+=("$file, line $numbers")
    done
    [ -n "$found" ] || fail "'$BEFORE' is not in ${files[*]}, so there is no version to change." \
        "A program needs a folder for each version, such as releases/1.4.0. An image needs a version, such as my-app:1.4.0"
    [ "${#wrong[@]}" -eq 0 ] || fail "behind '$BEFORE' there has to be a version such as 1.4.0 and nothing else. Correct:" "${wrong[@]}"

    # The version that goes, in a line that does not count, such as ENV=LIBRARY=/opt/my-app/releases/1.4.0/lib
    if [ "$kind" != text ]; then
        while read -r old; do
            for file in "${files[@]}"; do
                numbers=$(sed -E "/^($bom)?[[:space:]]*#/s/.*//; $address s/.*//" "$file" | grep -nE -- "${old//./\\.}([^[:alnum:]_.-]|\$)" | cut -d: -f1 | paste -sd, || true)
                [ -z "$numbers" ] || others+=("$file, line $numbers: $old")
            done
        done < <(grep -oE -- "$escaped$number" <<< "$found" | sort -u)
        if [ "${#others[@]}" -gt 0 ]; then
            echo "NOTE: these lines name the version from before as well, and stay as they are:"
            printf '  %s\n' "${others[@]}"
        fi
    fi

    # The files name the version that runs, whatever happens: after a rollback, that is the previous one again.
    code=2
    # Not next to the files, where a deploy.sh of an older toolkit has its own copies.
    copies=$(mktemp -d /run/production-toolkit/update.XXXXXX) || fail "There is no room in /run for a copy of the files."
    trap restore EXIT
    for i in "${!files[@]}"; do cp "${files[$i]}" "$copies/$i"; done
    # After Ctrl+C or a lost connection, the installer puts the old version back. Wait for it, and then restore the files.
    trap : INT TERM HUP PIPE
    changed=("${files[@]}")
    for i in "${!files[@]}"; do
        # Writes into the same file and does not replace it, so that its owner and its rights stay.
        sed -E "$address s$s$left($escaped)$number$s\1\2$version${s}g" "$copies/$i" > "${files[$i]}"
    done
    code=0
    "$TOOLKIT_DIR/install.sh" --config "$CONFIG_FILE" || code=$?
}

# shellcheck disable=SC2329 # the trap calls it
restore() {
    local i
    if [ "$code" -ne 0 ]; then
        for i in "${!changed[@]}"; do
            cat "$copies/$i" > "${changed[$i]}" || { echo "ERROR: ${changed[$i]} could not be restored. Its content is in $copies/$i" >&2; exit "$code"; }
        done
    fi
    rm -rf "$copies"
    exit "$code"
}

changed=()
copies=""
main "$@"
exit "$code"
