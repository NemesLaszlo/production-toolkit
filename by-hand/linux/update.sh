#!/usr/bin/env bash
# Starts another version of a service that was set up with docs/by-hand/linux.md, and goes back when it does not answer.
#
#   sudo update.sh NAME VERSION ADDRESS [SECONDS]
#   sudo update.sh my-app 1.1.0 http://127.0.0.1:8080/health
#
# The files of the version have to be in /opt/NAME/releases/VERSION before. SECONDS: how long it may take, 60 without it.
# Exit code: 0 the version runs, 1 it did not and the old one is back, 2 nothing was changed.
set -euo pipefail

fail() {
    echo "ERROR: $1" >&2
    shift
    [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
    exit 2
}

[ "$#" -eq 3 ] || [ "$#" -eq 4 ] || fail "This needs a name, a version and an address." "sudo $0 my-app 1.1.0 http://127.0.0.1:8080/health"
NAME=$1 VERSION=$2 ADDRESS=$3 SECONDS_TO_WAIT=${4:-60}
[[ "$NAME" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || fail "'$NAME' is not the name of a service."
[[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || fail "'$VERSION' is not a version."
[[ "$ADDRESS" =~ ^https?://[^[:space:]]+$ ]] || fail "'$ADDRESS' is not an address. It starts with http://"
[[ "$SECONDS_TO_WAIT" =~ ^[1-9][0-9]{0,3}$ ]] || fail "'$SECONDS_TO_WAIT' is not a number of seconds."
[ "$(id -u)" -eq 0 ] || fail "This needs root. Run it with sudo."
for tool in curl flock; do command -v "$tool" > /dev/null || fail "This needs $tool. Install it first."; done

FOLDER=/opt/$NAME
NEW=releases/$VERSION
[ -f "/etc/systemd/system/$NAME.service" ] || fail "There is no /etc/systemd/system/$NAME.service."
[ -L "$FOLDER/current" ] || fail "$FOLDER/current is not a link to the version that runs."
[ -d "$FOLDER/$NEW" ] || fail "There is no folder $FOLDER/$NEW. Copy the version there first."
[ -n "$(ls -A "$FOLDER/$NEW")" ] || fail "The folder $FOLDER/$NEW is empty."
# Whoever can change a folder above can exchange the version as well.
loose=$(find "$FOLDER" "$FOLDER/releases" -maxdepth 0 \( ! -user root -o -perm /022 \) -print -quit)
[ -z "$loose" ] || fail "Not only root can change $loose." "sudo chown root:root $loose && sudo chmod 755 $loose"
loose=$(find "$FOLDER/$NEW" ! -type l \( ! -user root -o -perm /022 \) -print -quit)
[ -z "$loose" ] || fail "Not only root can change $loose." \
    "sudo chown -R root:root $FOLDER/$NEW && sudo chmod -R u=rwX,go=rX $FOLDER/$NEW"

# Only one update at a time. Nobody but root can open this file.
umask 077
exec 9> "/run/$NAME-update.lock"
flock -n 9 || fail "Another update of $NAME is running."
umask 022
OLD=$(readlink "$FOLDER/current")
[ "$OLD" != "$NEW" ] || fail "$NAME runs $VERSION already. To start it again: sudo systemctl restart $NAME"

# In one step: there is no moment without a version.
switch_to() { ln -sfn "$1" "$FOLDER/current.new" && mv -T "$FOLDER/current.new" "$FOLDER/current"; }

answers() {
    local end=$((SECONDS + SECONDS_TO_WAIT))
    until curl --noproxy '*' --fail --silent --output /dev/null --max-time 5 "$ADDRESS"; do
        [ "$SECONDS" -lt "$end" ] || return 1
        sleep 1
    done
}

go_back() {
    # Nothing may stop this any more, also not a message that nobody can read because the connection is lost.
    trap '' HUP INT TERM PIPE
    set +e
    echo "$VERSION does not work. The last lines of its log:" >&2
    journalctl -u "$NAME" -n 20 --no-pager >&2
    if switch_to "$OLD" && systemctl restart "$NAME" && answers; then
        echo "$OLD runs again." >&2
    else
        echo "$OLD was started again, but does not answer. Look at: sudo journalctl -u $NAME -n 50" >&2
    fi
    exit 1
}

trap '' PIPE
echo "$NAME: from $OLD to $NEW" || true
trap go_back HUP INT TERM
switch_to "$NEW" || fail "The link $FOLDER/current could not be changed. $OLD still runs."
if ! systemctl restart "$NAME" || ! answers; then go_back; fi
# From here on it is done, also when nobody can read the messages.
trap '' HUP INT TERM PIPE
set +e
echo "$NAME $VERSION runs."
echo "To go back: sudo $0 $NAME ${OLD##*/} $ADDRESS"
exit 0
