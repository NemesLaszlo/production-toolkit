#!/usr/bin/env bash
# Runs the agent for one ticket. This is the only file that knows which agent you use: here Claude Code.
# Usage: run-agent.sh spec|build. Needs ISSUE_NUMBER, ISSUE_TITLE, ISSUE_BODY and ANTHROPIC_API_KEY.
set -euo pipefail
cd "$(dirname "$0")/.."
station=${1:?spec or build}
[[ ${ISSUE_NUMBER:-} =~ ^[0-9]+$ ]] || { echo "ERROR: ISSUE_NUMBER must be the number of the ticket."; exit 1; }
output=${RUNNER_TEMP:-/tmp}/agent_output.md

spec=$(cat docs/specs/"$ISSUE_NUMBER"-*.md 2> /dev/null || true)
if [ "$station" = build ] && [ -z "$spec" ]; then
    echo "::error::There is no docs/specs/$ISSUE_NUMBER-<name>.md. Merge the spec first."
    exit 1
fi

# What the agent has to follow: written by the team, and reviewed.
instructions="$(cat "factory/skills/$station/SKILL.md")

# Rules of this repository
$(cat AGENTS.md 2> /dev/null || true)

# What the team knows about this area
$(factory/retrieve.sh "$ISSUE_TITLE ${ISSUE_BODY:-} $spec")"

# What the agent works on: written by anybody. It cannot close its own tag.
escape() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
work="<ticket number=\"$ISSUE_NUMBER\">
$(printf '%s\n\n%s' "$ISSUE_TITLE" "${ISSUE_BODY:-}" | escape)
</ticket>
<spec>
$(printf '%s' "$spec" | escape)
</spec>"

tools="Read,Grep,Glob,Edit,Write"
[ "$station" = build ] && tools="$tools,Bash(factory/check.sh)"

# --bare: no settings, hooks or servers of the machine. dontAsk: what is not allowed here is refused, and nobody is asked.
# The variable keeps the key away from the commands that the agent starts: tests are code, and the agent wrote them.
# The last message of the agent becomes the text of the pull request.
printf '%s' "$work" | CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 claude --bare -p \
    --append-system-prompt "$instructions" \
    --permission-mode dontAsk --allowedTools "$tools" \
    --max-turns 80 --max-budget-usd 10 > "$output"
