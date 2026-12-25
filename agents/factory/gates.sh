#!/usr/bin/env bash
# Decides whether the change of an agent may become a pull request. No model takes part in this.
# Usage: gates.sh spec|build <base commit>. Compares what is staged with the base. ISSUE_NUMBER is the number of the ticket.
set -euo pipefail

# What measures the agent, and what steers it. Only a person changes these, in a pull request of their own.
PROTECTED=(docs/specs docs/kb tests/e2e factory .github CODEOWNERS docs/CODEOWNERS AGENTS.md CLAUDE.md .claude '*.editorconfig')
# Lines that switch a check off. These are for .NET, JavaScript, Python and shell. Add those of your tools.
SILENCED='#pragma warning disable|SuppressMessage|<NoWarn>|\bSkip *=|eslint-disable|@ts-ignore|@ts-expect-error|\b(it|test|describe)\.(skip|only)|# *noqa|# *type: *ignore|pytest\.mark\.skip|shellcheck disable'
# More than this is not read with care by anybody. Files that a tool writes do not count.
LONGEST=400
GENERATED=(':(exclude)*.lock' ':(exclude)*package-lock.json' ':(exclude)*packages.lock.json')

station=${1:?spec or build} base=${2:?the base commit}
[[ ${ISSUE_NUMBER:-} =~ ^[0-9]+$ ]] || { echo "ERROR: ISSUE_NUMBER must be the number of the ticket."; exit 1; }
failed=0
finding() { # finding <what is wrong> <details>
    echo "::error::$1"
    printf '%s\n' "$2" | head -20
    failed=1
}
changed() { git -c core.quotePath=false diff --cached --no-renames "$@"; }

if changed --quiet "$base"; then
    finding "The agent changed nothing." "Read its last message."
fi

case "$station" in
    build)
        touched=$(changed --name-only "$base" -- "${PROTECTED[@]}")
        [ -z "$touched" ] || finding "The change touches what measures it. A person has to do that." "$touched"

        # In a shell pipe, grep without a match is no error here.
        silenced=$(changed -U0 "$base" | grep -E '^\+[^+]' | grep -E "$SILENCED" || true)
        [ -z "$silenced" ] || finding "The change switches a check off. Repair the reason instead." "$silenced"

        lines=$(changed --numstat "$base" -- . "${GENERATED[@]}" | awk '{ sum += $1 + $2 } END { print sum + 0 }')
        [ "$lines" -le "$LONGEST" ] || finding "The change has $lines lines, and $LONGEST are allowed. Split the ticket." ""
        ;;
    spec)
        outside=$(changed --name-only "$base" -- . ":(exclude,glob)docs/specs/$ISSUE_NUMBER-*.md")
        [ -z "$outside" ] || finding "A spec changes only docs/specs/$ISSUE_NUMBER-<name>.md." "$outside"

        specs=$(git ls-files "docs/specs/$ISSUE_NUMBER-*.md")
        if [ -z "$specs" ] || [ "$(wc -l <<< "$specs")" -ne 1 ]; then
            finding "There must be exactly one docs/specs/$ISSUE_NUMBER-<name>.md." "$specs"
        else
            criteria=$(git show ":$specs" | awk '/^## /{ on = /^## Done means[[:space:]]*$/ } on && /^[0-9]+\./')
            [ -n "$criteria" ] || finding "The spec has no numbered list under \"## Done means\"." ""
            unchecked=$(grep -v 'Checked by: *[^ ]' <<< "$criteria" || true)
            [ -z "$unchecked" ] || finding "These lines do not say how they are checked (\"Checked by: ...\")." "$unchecked"
        fi
        ;;
    *) echo "ERROR: unknown station $station"; exit 1 ;;
esac
[ "$failed" -eq 0 ] && echo "The gates for $station are open."
exit "$failed"
