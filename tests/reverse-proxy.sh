#!/usr/bin/env bash
# Starts nginx and Apache with the examples in reverse-proxy/, in front of a small application, and checks both from the
# outside. The oldest supported versions and current ones run at the same time.
# Usage:  bash tests/reverse-proxy.sh        needs Docker and openssl
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave the paths inside the containers alone

name=app.example.test
run=sdt-proxy-$$
python=python:3.14-alpine
proxies=(nginx:1.18-alpine nginx:1.31-alpine httpd:2.4.52-alpine httpd:2.4-alpine)

work=$(mktemp -d)
# shellcheck disable=SC2329  # called by the trap
cleanup() {
    docker ps -aq --filter "label=$run" | xargs -r docker rm -f > /dev/null 2>&1 || true
    docker network rm "$run" > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

# Docker Desktop wants C:/... and not the /tmp/... of Git Bash.
host_path() { if command -v cygpath > /dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
files=$(host_path "$work")
tests=$(host_path "$PWD/tests/reverse-proxy")

(
    cd "$work"
    printf '[req]\ndistinguished_name=n\nx509_extensions=e\nprompt=no\n[n]\nCN=%s\n[e]\nsubjectAltName=DNS:%s\nbasicConstraints=critical,CA:TRUE\nsubjectKeyIdentifier=hash\n' \
        "$name" "$name" > openssl.cnf
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config openssl.cnf -keyout key.pem -out cert.pem 2> /dev/null
)
chmod 755 "$work"
for server in nginx apache; do
    sed -e "s|__SERVER_NAME__|$name|g" -e 's|__UPSTREAM__|backend:8080|g' \
        -e 's|__CERTIFICATE__|/test/cert.pem|g' -e 's|__CERTIFICATE_KEY__|/test/key.pem|g' \
        "reverse-proxy/$server/app.conf" > "$work/$server.conf"
    if grep -v '^#' "$work/$server.conf" | grep -n '__'; then
        echo "FAIL  a placeholder is left in $server.conf"
        exit 1
    fi
done
cp tests/reverse-proxy/httpd.conf "$work/httpd.conf"

docker network create --label "$run" "$run" > /dev/null
docker run -d --name "$run-backend" --label "$run" --network "$run" --network-alias backend \
    -v "$tests:/tests:ro" "$python" python /tests/backend.py > /dev/null

check_proxy() {
    local image=$1 container=$2 config
    case "$image" in
        nginx:*) config=(-v "$files/nginx.conf:/etc/nginx/conf.d/default.conf:ro") ;;
        *) config=(-v "$files/httpd.conf:/usr/local/apache2/conf/httpd.conf:ro") ;;
    esac
    docker run -d --name "$container" --label "$run" --network "$run" -v "$files:/test:ro" "${config[@]}" "$image" > /dev/null
    if ! docker run --rm --label "$run" --network "$run" -v "$tests:/tests:ro" -v "$files:/test:ro" "$python" \
        python /tests/check.py "$container" "$name" /test/cert.pem; then
        docker logs "$container" 2>&1 | tail -n 20
        return 1
    fi
}

pids=()
for i in "${!proxies[@]}"; do
    check_proxy "${proxies[$i]}" "$run-$i" > "$work/result-$i" 2>&1 &
    pids+=($!)
done

status=0
for i in "${!proxies[@]}"; do
    wait "${pids[$i]}" || status=1
    echo "== ${proxies[$i]}"
    cat "$work/result-$i"
done
echo "$(cat "$work"/result-* | grep -c '^ok') passed, $(cat "$work"/result-* | grep -c '^FAIL' || true) failed"
exit "$status"
