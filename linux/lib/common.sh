# shellcheck shell=bash
# Shared by all scripts in linux/: the names that mark what belongs to the toolkit, messages, and how an installed service
# is found.

# shellcheck disable=SC2034 # the other scripts use these
readonly UNIT_DIR=/etc/systemd/system

readonly MARKER="# Managed by production-toolkit"
# shellcheck disable=SC2034
readonly LABEL="production-toolkit.service"
# The description of a system account that install.sh created
# shellcheck disable=SC2034 # install.sh and uninstall.sh use it
readonly ACCOUNT_COMMENT="production-toolkit"
# The Compose files of installed projects. A service runs with what was installed, and not with a file that somebody edits.
# shellcheck disable=SC2034
readonly COMPOSE_DIR=/etc/production-toolkit

# Prints an error with optional hints and stops. Exit code 2 means: a check failed and nothing was changed.
fail() {
    local hint
    echo "ERROR: $1" >&2
    shift
    for hint in "$@"; do echo "  $hint" >&2; done
    exit 2
}

trim() {
    local text="$1"
    text="${text#"${text%%[![:space:]]*}"}"
    printf '%s' "${text%"${text##*[![:space:]]}"}"
}

need_root() { [ "$(id -u)" -eq 0 ] || fail "This needs root. Run it with sudo."; }

require_name() {
    [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]] ||
        fail "'$1' is not a name: 1 to 31 lower-case letters, digits or hyphens, starting with a letter."
}

# ---------------------------------------------------------------------------------------------------------------------
# Installed services
# ---------------------------------------------------------------------------------------------------------------------

# is_ours <name>: a service of this name is installed, and this toolkit did it.
is_ours() { grep -qsF "$MARKER" "$UNIT_DIR/$1.service"; }

is_job() { grep -qsF "$MARKER" "$UNIT_DIR/$1.timer"; }

# unit_note <name> <note>: a value from the comments at the top of the unit, such as Source or Runs.
unit_note() { sed -n "s/^# $2: //p" "$UNIT_DIR/$1.service" | head -n 1; }

unit_property() { systemctl show -p "$2" --value "$1"; }

# need_access <file>: fails when a folder on the way is closed for this person. The file would look like one that does not exist.
need_access() {
    local folder
    folder=$(dirname "$1")
    until [ -d "$folder" ]; do folder=$(dirname "$folder"); done
    [ -x "$folder" ] || fail "Only root can open $folder. Run it with sudo."
}

# find_config <name or path>: prints the path of service.conf. A name is looked up in the installed services first, and then
# below /opt.
find_config() {
    local source
    case "$1" in
        */* | *.conf)
            if [ -d "$1" ]; then source="${1%/}/service.conf"; else source="$1"; fi
            need_access "$source"
            [ -f "$source" ] || fail "$source does not exist."
            echo "$source"
            return ;;
    esac
    require_name "$1"
    if is_ours "$1"; then
        source=$(unit_note "$1" Source)
        need_access "$source"
        [ -f "$source" ] || fail "$1 was installed from $source, which does not exist any more." \
            "Bring the file back, or name another one: a path in the place of $1."
    else
        source="/opt/$1/service.conf"
        need_access "$source"
        [ -f "$source" ] || fail "$1 is not installed, and there is no $source." "Create it with: sudo $TOOLKIT_COMMAND new $1"
    fi
    echo "$source"
}

# How the person can call the toolkit, for the messages.
# shellcheck disable=SC2034
TOOLKIT_COMMAND=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)/toolkit.sh

# Asks the service on this server, so the variables for the proxy of a company network must not count.
answers() { curl --noproxy '*' --fail --silent --location --max-time 5 --output /dev/null "$1"; }

# take_lock <name>: fails when another script has it. It ends with the script, however that ends. Whoever can
# open a file can lock it, so the folder is only for root: otherwise every user could hold back an update.
take_lock() {
    local fd
    install -d -m 700 /run/production-toolkit
    exec {fd}> "/run/production-toolkit/$1.lock" || return 1
    flock --nonblock "$fd"
}

# Two at the same time would stop and start the same service.
lock_service() { take_lock "$1" || fail "Another installation of $1 runs at the moment. Try again when it is done."; }

# image_name <image>: without its version. A colon in front of a slash belongs to the port of a registry: registry:5000/my-app
image_name() {
    local name="${1%%@*}"
    [[ "${name##*/}" != *:* ]] || name="${name%:*}"
    echo "$name"
}

# record <name> <result> <what>: one line in the journal for "toolkit.sh history". Never with a value of ENV.
record() {
    logger -t production-toolkit -- "$1  $2  $3  by ${SUDO_USER:-$(id -un)}" 2> /dev/null || true
}
