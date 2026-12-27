#!/usr/bin/env bash
# Updates several servers, one after the other, so that the others can work meanwhile. It runs in the pipeline, not on the
# servers. Each of them, Linux or Windows, needs deploy.sh or deploy.ps1 with a key that may start only this script.
# How it fits together: docs/production/several-servers.md
#
# Usage:  ./rollout.sh 1.4.0 deploy@app1.example.com deploy@app2.example.com
#
# The first server that fails ends the rollout. It has put its old version back by itself, and the servers after it were not
# touched. To bring those before it back as well, run the script again with the old version. Run one rollout at a time.
set -euo pipefail

# Seconds between two servers. The load balancer has to find out that the first one works again before the next one stops.
PAUSE=${PAUSE:-15}
[[ "$PAUSE" =~ ^[0-9]+$ ]] || { echo "ERROR: PAUSE is a number of seconds, not '$PAUSE'." >&2; exit 2; }

version=${1:-}
if ! [[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z._-]{0,127}$ && "$version" == *[0-9]* ]] || [ "$#" -lt 2 ]; then
    echo "ERROR: '$version' is not a version such as 1.4.0, or no server is named. Usage: $0 VERSION SERVER..." >&2
    exit 2
fi
shift

done_servers=()
while [ "$#" -gt 0 ]; do
    echo "== $1"
    code=0
    # Without -n, ssh would read what belongs to the script. A connection that is dead ends after a minute. The two hyphens: a
    # name that begins with one is no option.
    ssh -n -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -- "$1" "$version" || code=$?
    if [ "$code" -ne 0 ]; then
        echo "ERROR: $1 ended with exit code $code, so the rollout stops here." >&2
        case "$code" in
            1) echo "  $1 runs its old version again." >&2 ;;
            2) echo "  Nothing was changed on $1." >&2 ;;
            *) echo "  The connection failed or was lost. Look at $1 before you go on: the update may have gone on without it." >&2 ;;
        esac
        echo "  On $version: ${done_servers[*]:-no server}. Not touched: ${*:2}" >&2
        exit 1
    fi
    done_servers+=("$1")
    shift
    [ "$#" -eq 0 ] || sleep "$PAUSE"
done
echo "All servers run $version: ${done_servers[*]}"
