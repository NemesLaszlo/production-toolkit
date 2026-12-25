#!/usr/bin/env bash
# Prints the entries of docs/kb that fit a text: those with one of their keywords in it.
# Usage: retrieve.sh "<text>". A few entries that fit help an agent more than all of them.
set -euo pipefail
cd "$(dirname "$0")/.."
text=${1:-}
printed=0
for file in docs/kb/*.md; do
    [ -e "$file" ] || continue
    IFS=',' read -ra keywords < <(sed -n 's/^Keywords: *//p' "$file" | head -1 | tr -d '\r'; echo)
    for keyword in "${keywords[@]}"; do
        read -r keyword <<< "$keyword" || true # without the spaces around it
        [ -n "$keyword" ] || continue
        if grep -qiwF -- "$keyword" <<< "$text"; then
            printf '%s\n\n' "--- $file ---"
            cat "$file"
            echo
            printed=$((printed + 1))
            break
        fi
    done
    if [ "$printed" -eq 5 ]; then break; fi
done
