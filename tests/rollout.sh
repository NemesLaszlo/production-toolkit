#!/usr/bin/env bash
# Tests pipeline/rollout.sh with an ssh that only writes down who was called. Needs nothing but Bash.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
# The last two arguments are the server and the version. The name of the server decides how it ends.
cat > "$work/bin/ssh" << 'EOF'
#!/usr/bin/env bash
echo "${*: -2}" >> "$CALLS"
case "${*: -2:1}" in *broken*) exit 1 ;; *refuses*) exit 2 ;; *gone*) exit 255 ;; esac
EOF
chmod +x "$work/bin/ssh"
export PATH="$work/bin:$PATH" CALLS="$work/calls" PAUSE=0
failed=0

# rollout <description> <exit code> <part of the output> <servers that were called> <argument>...
rollout() {
    local description=$1 code=$2 part=$3 calls=$4 output status=0
    shift 4
    : > "$CALLS"
    output=$(./pipeline/rollout.sh "$@" 2>&1) || status=$?
    if [ "$status" -eq "$code" ] && [[ "$output" == *"$part"* ]] && [ "$(cut -d' ' -f1 "$CALLS" | paste -sd' ')" == "$calls" ] &&
        { [ -z "$calls" ] || [ "$(cut -d' ' -f2 "$CALLS" | sort -u)" == "$1" ]; }; then
        echo "ok    $description"
    else
        echo "FAIL  $description: exit code $status, called: $(paste -sd, "$CALLS"), output: $output"
        failed=1
    fi
}

rollout "updates one server after the other" 0 "All servers run 1.4.0: a b c" "a b c" 1.4.0 a b c
rollout "stops at the first one that rolls back" 1 "On 1.4.0: a. Not touched: c d" "a broken" 1.4.0 a broken c d
rollout "says when nothing was changed" 1 "Nothing was changed on refuses" "refuses" 1.4.0 refuses b
rollout "says when the state is not known" 1 "The connection failed or was lost" "a gone" 1.4.0 a gone c
rollout "refuses what is not a version" 2 "is not a version" "" "1.4.0; id" a
rollout "takes other versions than numbers" 0 "All servers run v1.4.0-rc.1: a" "a" v1.4.0-rc.1 a
rollout "refuses latest" 2 "is not a version" "" latest a
rollout "refuses to run without a server" 2 "no server is named" "" 1.4.0
PAUSE=soon rollout "refuses a pause that is no number" 2 "PAUSE is a number" "" 1.4.0 a b
exit "$failed"
