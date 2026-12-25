#!/usr/bin/env bash
# Starts nginx and Apache with the examples in reverse-proxy/, in front of a small application, and checks both from the
# outside. The oldest supported versions and current ones run at the same time. HAProxy gets two servers, each with its own
# nginx, and one after the other is stopped while a client asks without a pause.
# Usage:  bash tests/reverse-proxy.sh        needs Docker and openssl
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave the paths inside the containers alone

name=app.example.test
run=sdt-proxy-$$
python=python:3.14-alpine
balancers=(haproxy:2.8-alpine haproxy:3.4-alpine)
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

# One balancer with two servers of its own: the application, and nginx with HTTPS in front of it.
check_balancer() {
    local image=$1 id=$2 n subnet dir="$work/$2"
    subnet=$(docker network inspect -f '{{(index .IPAM.Config 0).Subnet}}' "$run")
    mkdir "$dir"
    chmod 755 "$dir"
    cat "$work/cert.pem" "$work/key.pem" > "$dir/haproxy.pem"
    cp "$work/cert.pem" "$dir/"
    chmod 644 "$dir/haproxy.pem"
    for n in 1 2; do
        # The addition of docs/reverse-proxy.md, "Another proxy in front"
        { printf 'set_real_ip_from %s;\nreal_ip_header X-Forwarded-For;\nreal_ip_recursive on;\n' "$subnet"
          sed "s|http://backend:8080|http://127.0.0.1:8080|" "$work/nginx.conf"; } > "$dir/nginx$n.conf"
        docker run -d --name "$id-web$n" --hostname "server$n" --label "$run" --network "$run" -v "$files:/test:ro" \
            -v "$files/$id/nginx$n.conf:/etc/nginx/conf.d/default.conf:ro" nginx:1.31-alpine > /dev/null
        # In the network of its server, so that nginx reaches it on 127.0.0.1 and nobody else does.
        docker run -d --name "$id-app$n" --label "$run" --network "container:$id-web$n" -e BIND=127.0.0.1 -v "$tests:/tests:ro" "$python" \
            python /tests/backend.py > /dev/null
    done
    sed -e "s|__SERVER_NAME__|$name|g" -e 's|__CERTIFICATE__|/test/haproxy.pem|' -e 's|__CA__|/test/cert.pem|' -e 's|__HEALTH_PATH__|/health|' \
        -e "s|__SERVER_1__|$id-web1:443|" -e "s|__SERVER_2__|$id-web2:443|" reverse-proxy/haproxy/haproxy.cfg > "$dir/haproxy.cfg"
    # The image starts without root, and Docker lets it open the ports.
    docker run -d --name "$id" --label "$run" --network "$run" --sysctl net.ipv6.conf.lo.disable_ipv6=0 \
        -v "$files/$id:/test:ro" "$image" haproxy -f /test/haproxy.cfg > /dev/null
    docker run -d --name "$id-client" --label "$run" --network "$run" -v "$tests:/tests:ro" -v "$files/$id:/test:ro" "$python" \
        python /tests/failover.py "$id" "$name" /test/cert.pem > /dev/null
    until [ -n "$(docker logs "$id-client" 2>&1)" ]; do sleep 0.5; done
    # What an update does: the application stops, and comes back. Then the same with the whole second server.
    docker stop -t 1 "$id-app1" > /dev/null; sleep 4; docker start "$id-app1" > /dev/null; sleep 8
    docker stop -t 1 "$id-web2" > /dev/null; sleep 4; docker start "$id-web2" > /dev/null; docker restart -t 1 "$id-app2" > /dev/null; sleep 6
    touch "$dir/stop"
    local result=0
    result=$(docker wait "$id-client")
    docker logs "$id-client" 2>&1 | grep -v '^ready' || true
    docker run --rm --label "$run" --network "$run" -v "$tests:/tests:ro" -v "$files:/test:ro" "$python" \
        python /tests/check.py "$id" "$name" /test/cert.pem || result=1
    if docker run --rm --label "$run" --network "container:$id" "$python" python -c '
import http.client, ssl
connection = http.client.HTTPSConnection("[::1]", timeout=10, context=ssl._create_unverified_context())
connection.request("GET", "/health")
plain = http.client.HTTPConnection("[::1]", timeout=10)
plain.request("GET", "/")
raise SystemExit((connection.getresponse().status, plain.getresponse().status) != (200, 301))'; then
        echo "ok    it also answers over IPv6"
    else
        echo "FAIL  it does not answer over IPv6"
        result=1
    fi
    [ "$result" -eq 0 ] || { docker logs "$id" 2>&1 | tail -n 20; return 1; }
}

pids=()
for i in "${!proxies[@]}"; do
    check_proxy "${proxies[$i]}" "$run-$i" > "$work/result-$i" 2>&1 &
    pids+=($!)
done
for image in "${balancers[@]}"; do
    i=${#pids[@]}
    proxies+=("$image")
    check_balancer "$image" "$run-$i" > "$work/result-$i" 2>&1 &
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
