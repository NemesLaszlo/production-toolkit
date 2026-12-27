# shellcheck shell=bash
# Helpers for the Linux tests. A test file sources this one, defines functions named test_*, and ends with run_tests.

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
# The test files use these.
# shellcheck disable=SC2034
{
    INSTALL="$REPO/linux/install.sh"
    UNINSTALL="$REPO/linux/uninstall.sh"
    TOOLKIT="$REPO/toolkit.sh"
}
FAILED=0

# Every test runs in a subshell, where this stops it.
die() {
    echo "      $*" >&2
    exit 1
}

# expect <text> <command...>: the command succeeds and prints the text.
expect() {
    local text="$1" out
    shift
    out=$("$@" 2>&1) || die "failed ($?): $*"$'\n'"$out"
    grep -qF -- "$text" <<< "$out" || die "'$text' is missing in the output of: $*"$'\n'"$out"
}

# refuse <exit code> <text> <command...>: the command fails with this exit code and says why.
refuse() {
    local code="$1" text="$2" out status=0
    shift 2
    out=$("$@" 2>&1) || status=$?
    [ "$status" -eq "$code" ] || die "exit code $status instead of $code: $*"$'\n'"$out"
    grep -qF -- "$text" <<< "$out" || die "'$text' is missing in the output of: $*"$'\n'"$out"
}

# wait_for <seconds> <command...>
wait_for() {
    local end=$((SECONDS + $1))
    shift
    until "$@" > /dev/null 2>&1; do
        [ "$SECONDS" -lt "$end" ] || die "still not true: $*"
        sleep 0.5
    done
}

# run_tests [filter]
run_tests() {
    local name start ran=0
    for name in $(declare -F | awk '{ print $3 }' | grep '^test_' | grep -e "${1:-.}"); do
        start=$SECONDS
        ran=$((ran + 1))
        # Not in an "if": bash would switch "set -e" off inside.
        set +e
        (set -euo pipefail; "$name")
        # shellcheck disable=SC2181
        if [ $? -eq 0 ]; then
            echo "ok    ${name#test_} ($((SECONDS - start)) s)"
        else
            echo "FAIL  ${name#test_}"
            FAILED=$((FAILED + 1))
        fi
    done
    [ "$ran" -gt 0 ] || { echo "FAIL  no test matches ${1:-.}"; exit 1; }
    [ "$FAILED" -eq 0 ] || { echo "$FAILED failed"; exit 1; }
}
