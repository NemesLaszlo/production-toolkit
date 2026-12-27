#!/usr/bin/env bash
# Runs the statements of ai/jobs in real databases: several workers at once, a dead worker, a cancelled job.
# Then the C# worker (JobTests.cs) does the same with the same database.
# Usage: jobs.sh [postgresql|sqlserver]. Needs Docker and .NET. Without an argument both run at the same time.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows would change /opt/... into a Windows path
cd "$(dirname "$0")/../.."

[ -n "${PTK_BUILT:-}" ] || dotnet build --nologo -v quiet ai/dotnet/AiParts.Tests
export PTK_BUILT=1
if [ $# -eq 0 ]; then
    bash "$0" postgresql & one=$!
    bash "$0" sqlserver & two=$!
    status=0
    wait "$one" || status=1
    wait "$two" || status=1
    exit "$status"
fi

kind=$1
file=ai/jobs/$kind.sql
name=ptk-jobs-$kind-$$
password="Test-$RANDOM-$RANDOM-aB"
work=$(mktemp -d)
trap 'docker rm -fv "$name" > /dev/null 2>&1 || true; rm -rf "$work"' EXIT

if [ "$kind" = postgresql ]; then
    docker run -d --rm --name "$name" -p 127.0.0.1::5432 -e POSTGRES_PASSWORD="$password" postgres:19.0-alpine > /dev/null
    sql() { docker exec -i "$name" psql -U postgres -h 127.0.0.1 -qtA -F ' ' -v ON_ERROR_STOP=1; }
    old="now() - interval '10 minutes'"
    new_id="gen_random_uuid()"
else
    docker run -d --rm --name "$name" -e ACCEPT_EULA=Y -e MSSQL_SA_PASSWORD="$password" -p 127.0.0.1::1433 mcr.microsoft.com/mssql/server:2025-latest > /dev/null
    sql() {
        { echo 'SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;'; cat; } |
            docker exec -i -e SQLCMDPASSWORD="$password" "$name" /opt/mssql-tools18/bin/sqlcmd -C -S 127.0.0.1 -U sa -h -1 -W -b -i /dev/stdin
    }
    old="dateadd(minute, -10, sysutcdatetime())"
    new_id="newid()"
fi

# statement <block> [name=value ...]: a block of the file with its parameters filled in
statement() {
    local text pair
    text=$(awk -v block="$1" '/^-- [a-z]+(:|$)/ { on = ($2 == block || $2 == block ":"); next } on && !/^--/' "$file")
    [ -n "$text" ] || { echo "FAIL  $file has no block $1" >&2; return 1; }
    shift
    for pair in "$@"; do
        text=$(sed -E "s/[:@]${pair%%=*}\b/'${pair#*=}'/g" <<< "$text")
    done
    printf '%s\n' "$text"
}
failed=0
check() { # check <name> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok    $kind: $1"; else echo "FAIL  $kind: $1: expected '$2', got '$3'"; failed=1; fi
}
id() { printf '00000000-0000-0000-0000-%012d' "$1"; }
rows() { # rows <block> [name=value ...]: how many ids come back. An error of the database ends the test
    local answer
    answer=$(statement "$@" | sql) || { echo "an error of the database"; return; }
    { grep -c '^0000' || true; } <<< "$answer"
}
count() { sql <<< "SELECT count(*) FROM ai_jobs WHERE $1;" | tr -d '[:space:]'; }

for second in $(seq 60); do
    if answer=$(sql <<< 'SELECT 1;' 2>&1); then break; fi
    if [ "$second" = 60 ]; then echo "FAIL  $kind does not start: $answer"; exit 1; fi
    sleep 1
done
statement setup | sql > /dev/null

for n in $(seq 40); do statement enqueue id="$(id "$n")" kind=analysis subject_id="doc-$n" requested_by=anna; done | sql > /dev/null
check "a second click gets no row" 0 "$(rows enqueue id="$(id 99)" kind=analysis subject_id=doc-1 requested_by=ben)"
check "and finds the open job" 40 "$(count '1 = 1')"

# Eight workers take jobs at the same time until there are none left.
for w in $(seq 8); do
    for _ in $(seq 8); do statement claim claim="$(id $((1000 + w)))" kinds=other,analysis; done | sql > "$work/$w" &
done
wait
sort "$work"/* | grep -oiE '0000000[0-9]{5} analysis' | sort > "$work/claimed" || true
check "eight workers together take all jobs" 40 "$(wc -l < "$work/claimed" | tr -d ' ')"
check "nobody takes a job that another one has" "" "$(uniq -d "$work/claimed")"

statement enqueue id="$(id 98)" kind=new subject_id=doc-1 requested_by=ben | sql > /dev/null
check "a job of a kind that this version does not know stays in the queue" 0 "$(rows claim claim="$(id 1001)" kinds=other,analysis)"
sql <<< "DELETE FROM ai_jobs WHERE id = '$(id 98)';" > /dev/null

mine=$(id 1001); other=$(id 1002)
sql <<< "UPDATE ai_jobs SET claimed_by = '$mine' WHERE id = '$(id 1)'; UPDATE ai_jobs SET claimed_by = '$other', heartbeat_at = $old WHERE id = '$(id 2)';" > /dev/null
check "a heartbeat of the right worker counts" 1 "$(rows heartbeat id="$(id 1)" claim="$mine" step=reading)"
check "and one of another worker does not" 0 "$(rows heartbeat id="$(id 1)" claim="$other" step=reading)"

statement recover | sql > /dev/null
check "the job of a dead worker is back in the queue, and only that one" 1 "$(count "status = 'queued'")"
check "the dead worker cannot save anything any more" 0 "$(rows finish id="$(id 2)" claim="$other" status=done problem=)"
for _ in 1 2; do
    statement claim claim="$other" kinds=analysis | sql > /dev/null
    sql <<< "UPDATE ai_jobs SET heartbeat_at = $old WHERE id = '$(id 2)';" > /dev/null
    statement recover | sql > /dev/null
done
check "after three attempts it has failed" 1 "$(count "status = 'failed' AND attempts = 3 AND finished_at IS NOT NULL")"

sql <<< "UPDATE ai_jobs SET started_at = $old, attempts = 1 WHERE id = '$(id 4)';" > /dev/null
statement expire | sql > /dev/null
check "ten minutes are not too long" 0 "$(count "problem = 'took too long'")"
sql <<< "UPDATE ai_jobs SET started_at = ${old/10/40} WHERE id = '$(id 4)';" > /dev/null
statement expire | sql > /dev/null
check "a job that hangs is stopped, although its worker is alive" 1 "$(count "status = 'failed' AND problem = 'took too long'")"
sql <<< "UPDATE ai_jobs SET claimed_by = '$mine', attempts = 1 WHERE id = '$(id 5)';" > /dev/null
check "a job goes back into the queue when the application stops" 1 "$(rows release id="$(id 5)" claim="$mine")"
check "and the attempt does not count" 1 "$(count "id = '$(id 5)' AND status = 'queued' AND attempts = 0")"
statement clean | sql > /dev/null
check "jobs of today are kept" 40 "$(count '1 = 1')"
sql <<< "UPDATE ai_jobs SET finished_at = ${old/10/200000} WHERE id = '$(id 4)';" > /dev/null
statement clean | sql > /dev/null
check "and an old one is deleted" 39 "$(count '1 = 1')"
check "a job cannot be finished with another word" 0 "$(rows finish id="$(id 1)" claim="$mine" status=queued problem=)"

check "a finished job is saved" 1 "$(rows finish id="$(id 1)" claim="$mine" status=done problem=)"
check "a finished job cannot be cancelled" 0 "$(rows cancel id="$(id 1)")"
check "a running job can" 1 "$(rows cancel id="$(id 3)")"
statement enqueue id="$(id 100)" kind=analysis subject_id=doc-1 requested_by=ben | sql > /dev/null
check "the subject of a finished job can be queued again" 1 "$(count "subject_id = 'doc-1' AND status = 'queued'")"
sql <<< "INSERT INTO ai_jobs (id, kind, subject_id, requested_by) VALUES ($new_id, 'other', 'doc-1', 'ben');" > /dev/null
check "another kind of job for it too" 2 "$(count "subject_id = 'doc-1' AND status = 'queued'")"

if [ "$kind" = postgresql ]; then
    connection="Host=127.0.0.1;Port=$(docker port "$name" 5432 | sed 's/.*://');Username=postgres;Password=$password"
else
    connection="Server=127.0.0.1,$(docker port "$name" 1433 | sed 's/.*://');User ID=sa;Password=$password;TrustServerCertificate=True"
fi
AI_TEST_DATABASE=$kind AI_TEST_CONNECTION=$connection dotnet run --no-build --project ai/dotnet/AiParts.Tests -- -class AiParts.Tests.JobTests || failed=1
exit "$failed"
