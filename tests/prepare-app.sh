#!/usr/bin/env bash
# Takes the programs out of docs/prepare-app.md and runs each one with a real database. The page promises: /health answers also
# without the database, /health/ready does not, it recovers by itself, a missing setting is named, and it stops when it is told to.
# Usage: bash tests/prepare-app.sh [node|python|dotnet]. Without an argument, all run at the same time.
# Needs Docker and the internet. It removes the containers, the network and the images that it has created, and nothing else.
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /app alone

if [ "$#" -eq 0 ]; then
    status=0
    jobs=()
    for kind in node python dotnet; do
        bash "$0" "$kind" &
        jobs+=("$!")
    done
    for job in "${jobs[@]}"; do wait "$job" || status=1; done
    [ "$status" = 0 ] && echo "All examples of docs/prepare-app.md work."
    exit "$status"
fi

kind=$1
name=ptk-prepare-$kind-$$
work=$(mktemp -d)
cleanup() {
    docker rm -fv "$name" "$name-db" > /dev/null 2>&1 || true
    docker network rm "$name" > /dev/null 2>&1 || true
    docker rmi -f "$name" > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
die() {
    echo "FAIL  $kind: $*" >&2
    docker logs --tail 20 "$name" >&2 2>&1 || true
    exit 1
}

# The first block of a language on the page
block() { awk -v start="\`\`\`$1" '$0 == start { on = 1; next } on && $0 == "```" { exit } on' docs/prepare-app.md; }

setting=DATABASE_URL
url=postgres://postgres:only-for-this-test@db:5432/postgres
case "$kind" in
    node)
        block js > "$work/server.js"
        port_settings=(-e HOST=0.0.0.0 -e PORT=8080)
        cat > "$work/Dockerfile" << 'EOF'
FROM node:26.15.1-trixie-slim
WORKDIR /app
RUN npm install --silent --no-fund --no-audit express pg
COPY server.js .
ENTRYPOINT ["node", "server.js"]
EOF
        ;;
    python)
        block python > "$work/main.py"
        port_settings=()
        cat > "$work/Dockerfile" << 'EOF'
FROM python:3.14-slim
WORKDIR /app
RUN pip install --quiet --root-user-action=ignore fastapi uvicorn "psycopg[binary]"
COPY main.py .
ENTRYPOINT ["python", "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080", "--timeout-graceful-shutdown", "8"]
EOF
        ;;
    dotnet)
        block csharp > "$work/Program.cs"
        setting=ConnectionStrings__Default
        url="Host=db;Username=postgres;Password=only-for-this-test;Database=postgres;Timeout=2"
        port_settings=(-e ASPNETCORE_URLS=http://0.0.0.0:8080)
        cat > "$work/Dockerfile" << 'EOF'
FROM mcr.microsoft.com/dotnet/sdk:10.0
WORKDIR /src
RUN dotnet new web --name MyApp --output . > /dev/null && dotnet add package Npgsql > /dev/null
COPY Program.cs .
RUN dotnet publish --nologo -v quiet -warnaserror -o /app
WORKDIR /app
ENTRYPOINT ["dotnet", "MyApp.dll"]
EOF
        ;;
    *) echo "Unknown: $kind" >&2; exit 2 ;;
esac

docker build --quiet --tag "$name" - < <(tar -C "$work" -c .) > /dev/null || die "the example does not build"

# Without the setting, it ends and names it
code=0
out=$(timeout 60 docker run --rm --name "$name" "$name" 2>&1) || code=$?
[ "$code" = 78 ] || die "without $setting it ends with $code and not 78: $out"
[[ "$out" == *"$setting is missing"* ]] || die "it does not name the missing setting: $out"

docker network create "$name" > /dev/null
start_database() {
    docker run -d --name "$name-db" --network "$name" --network-alias db -e POSTGRES_PASSWORD=only-for-this-test postgres:19.0-alpine > /dev/null
}
start_database
docker run -d --name "$name" --network "$name" -p 127.0.0.1::8080 -e "$setting=$url" "${port_settings[@]}" "$name" > /dev/null
address=http://$(docker port "$name" 8080)

# status <path> <expected>: asks for up to a minute
status() {
    local code='' i
    for ((i = 0; i < 60; i++)); do
        code=$(curl --noproxy '*' --silent --output /dev/null --max-time 5 --write-out '%{http_code}' "$address$1") || true
        [ "$code" != "$2" ] || return 0
        sleep 1
    done
    die "$1 answers $code and not $2"
}
status /health 200
status /health/ready 200

docker rm -fv "$name-db" > /dev/null
status /health/ready 503
status /health 200
body=$(curl --noproxy '*' --silent --max-time 5 "$address/health/ready")
[[ "${body,,}" != *postgres* && "${body,,}" != *password* && "${body,,}" != *"5432"* ]] || die "it tells the visitor about the database: $body"

start_database
status /health/ready 200

SECONDS=0
docker stop --time 20 "$name" > /dev/null
[ "$SECONDS" -lt 15 ] || die "it did not stop when it was told to"
code=$(docker inspect --format '{{.State.ExitCode}}' "$name")
[ "$code" = 0 ] || die "it ended with $code"
echo "ok    $kind"
