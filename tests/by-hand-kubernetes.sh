#!/usr/bin/env bash
# Follows docs/by-hand/kubernetes.md in a cluster, with the commands from the page and the files as they are: namespace, passwords,
# Gateway, installation, update, a version that does not start, monitoring, removal. Then it asks over HTTPS, as a browser would.
# Usage:  kind create cluster --name test && bash tests/by-hand-kubernetes.sh
# It only runs against a kind cluster without a namespace "my-app", and leaves Envoy Gateway and cert-manager there: delete the
# cluster afterwards. Needs Docker, kind, Helm 4, openssl and curl.
set -euo pipefail
cd "$(dirname "$0")/.."

context=$(kubectl config current-context)
[[ "$context" == kind-* ]] || { echo "The current kubectl context is '$context', which is not a kind cluster." >&2; exit 1; }
[ -z "$(kubectl get namespace my-app --ignore-not-found -o name)" ] || { echo "There is a namespace my-app already." >&2; exit 1; }

page=docs/by-hand/kubernetes.md
work=$(mktemp -d)
export KUBECONFIG=${KUBECONFIG:-$HOME/.kube/config}
# The page writes into the home folder.
export HOME=$work
forward=
finish() {
    local status=$?
    [ -z "$forward" ] || kill "$forward" 2> /dev/null || true
    if [ "$status" -ne 0 ]; then
        echo "FAIL  stopped after the lines above"
        kubectl get pods,gateway,httproute,hpa -A || true
        kubectl get events -n my-app --sort-by=.lastTimestamp | tail -n 25 || true
    fi
    rm -rf "$work"
}
trap finish EXIT

ok() { echo "ok    $1"; }
die() { echo "FAIL  $1"; exit 1; }
wait_for() { # <seconds> <command>...
    local end=$((SECONDS + $1))
    shift
    until "$@" > /dev/null 2>&1; do
        [ "$SECONDS" -lt "$end" ] || die "still not true: $*"
        sleep 1
    done
}

# step <number of the step> <number of the block> [sed expression]: runs one block of commands from the page
ran=()
step() {
    local code
    code=$(awk -v step="$1" -v number="$2" '
        /^## / { on = $2 == step; count = 0 }
        /^```/ { if (block) { block = 0; next } if ($0 == "```bash") { count++; block = 1; next } }
        block && on && count == number' "$page")
    [ -n "$code" ] || die "the page has no block $2 in step $1"
    [ "$#" -lt 3 ] || code=$(sed -E "$3" <<< "$code")
    ran+=("$1.$2")
    echo "----  step $1, block $2"
    eval "$code"
}

# The image that a person builds in step 1. It answers with its version and with the password.
for version in 1.0.0 1.1.0; do
    docker build -q -t "ghcr.io/me/my-app:$version" - > /dev/null << EOT
FROM busybox:1.38.0
USER 10001
CMD ["sh", "-c", "trap 'exit 0' TERM; mkdir /tmp/www; echo \"$version \$PASSWORD\" | tee /tmp/www/index.html > /tmp/www/health; httpd -f -p 8080 -h /tmp/www & wait"]
EOT
done
kind load docker-image ghcr.io/me/my-app:1.0.0 ghcr.io/me/my-app:1.1.0 --name "${context#kind-}"

copies() { [ "$(kubectl get deployment my-app -n my-app -o 'jsonpath={.status.availableReplicas} {.spec.template.spec.containers[0].image}')" = "3 ghcr.io/me/my-app:$1" ]; }
proxies() { [ "$(kubectl get deployment -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=public -o 'jsonpath={.items[0].status.availableReplicas}')" = 2 ]; }
# The controller of Envoy Gateway names the Service of its proxies itself.
connect() {
    [ -z "$forward" ] || kill "$forward" 2> /dev/null || true
    kubectl port-forward -n envoy-gateway-system "$(kubectl get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=public -o name)" \
        18443:443 18080:80 > /dev/null 2>&1 &
    forward=$!
}
ask() {
    curl --silent --fail --max-time 5 --cacert "$work/cert.pem" --resolve app.example.com:18443:127.0.0.1 \
        --header 'Host: app.example.com' https://app.example.com:18443/
}
answers() { [ "$(ask)" = "$1" ]; }

step 2 1
step 2 2
step 3 1
echo 'PASSWORD=first' > "$HOME/my-app.env"
step 3 2
step 4 1
# cert-manager would register an account at Let's Encrypt with every run of this test. So it only reaches private addresses.
kubectl apply -f - > /dev/null << 'EOT'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: no-internet, namespace: cert-manager }
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress: [{ to: [{ ipBlock: { cidr: 10.0.0.0/8 } }, { ipBlock: { cidr: 172.16.0.0/12 } }, { ipBlock: { cidr: 192.168.0.0/16 } }] }]
EOT
step 4 2
certificate() { [ "$(kubectl get certificate -n gateways -o 'jsonpath={.items[*].spec.dnsNames[*]} {.items[*].spec.issuerRef.name}')" = "app.example.com letsencrypt-staging" ]; }
wait_for 90 certificate
ok "cert-manager sees the Gateway, and asks for its certificate"
ok "namespace, passwords and Gateway"

# Let's Encrypt cannot reach this cluster. So the certificate is one that somebody brings, as gateway.yaml describes it.
kubectl annotate gateway public -n gateways cert-manager.io/cluster-issuer- > /dev/null
kubectl delete certificate -n gateways --all > /dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=app.example.com -addext subjectAltName=DNS:app.example.com \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2> /dev/null
kubectl create secret tls app-example-com-tls -n gateways --cert "$work/cert.pem" --key "$work/key.pem" --dry-run=client -o yaml |
    kubectl apply -f - > /dev/null

step 5 1
step 6 1 > "$work/check"
for object in deployment.apps service httproute.gateway.networking.k8s.io horizontalpodautoscaler.autoscaling networkpolicy.networking.k8s.io; do
    grep -q "^$object/my-app created (server dry run)" "$work/check" || die "the check does not name $object: $(cat "$work/check")"
done
[ -z "$(kubectl get deployment -n my-app -o name)" ] || die "the check has installed something"
step 6 2
step 6 3
wait_for 120 copies 1.0.0
ok "three copies run, with the files as they are"

wait_for 180 kubectl get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=public -o 'jsonpath={.items[0].metadata.name}'
wait_for 180 kubectl wait pod -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=public --for=condition=Ready --timeout 5s
connect
wait_for 60 answers "1.0.0 first"
ok "it answers over HTTPS, through the Gateway"
wait_for 120 proxies
[ "$(kubectl get poddisruptionbudget -n envoy-gateway-system -o name | grep -c gateways-public)" -eq 1 ] || die "all proxies can go at the same time: $(kubectl get poddisruptionbudget -A)"
ok "two proxies take the requests, and one of them has to stay"
# From elsewhere in the cluster, nobody gets in.
ran+=(9.1)
probe=$(step 9 1 2>&1) || true
[[ "$probe" == *"timed out"* ]] || die "a pod of another namespace can connect, or the question was not asked: $probe"
ok "the network is closed for everybody else"
redirect=$(curl --silent --max-time 5 --output /dev/null --write-out '%{http_code} %{redirect_url}' --header 'Host: app.example.com' http://127.0.0.1:18080/)
[[ "$redirect" == "301 https://app.example.com"* ]] || die "HTTP does not lead to HTTPS: $redirect"
ok "HTTP leads to HTTPS"

# Asks all the time during an update. A single request without an answer is a gap.
sed -i 's/tag: "1.0.0"/tag: "1.1.0"/' "$HOME/my-app/values.yaml"
(while [ ! -e "$work/stop" ]; do ask >> "$work/answers" || echo "no answer" >> "$work/answers"; sleep 0.2; done) &
asking=$!
step 7 1
wait_for 120 copies 1.1.0
# Until the last old pod has gone, not only until it was told to go.
three_pods() { [ "$(kubectl get pods -n my-app -o name | wc -l)" -eq 3 ]; }
wait_for 90 three_pods
touch "$work/stop"
wait "$asking"
wait_for 30 answers "1.1.0 first"
grep -q '1.0.0 first' "$work/answers" || die "nobody has asked during the update"
! grep -q 'no answer' "$work/answers" || die "$(grep -c 'no answer' "$work/answers") of $(wc -l < "$work/answers") requests had no answer during the update"
ok "an update has no gap: $(wc -l < "$work/answers") requests, all with an answer"

sed -i 's/tag: "1.1.0"/tag: "1.2.0"/' "$HOME/my-app/values.yaml"
if (step 7 1 's/--timeout 5m/--timeout 40s/'); then die "a version that is not in the registry counts as installed"; fi
wait_for 60 copies 1.1.0
answers "1.1.0 first" || die "the old version does not answer any more"
step 7 2
ok "a version that does not start replaces nothing"

sed -i 's/tag: "1.2.0"/tag: "1.0.0"/' "$HOME/my-app/values.yaml"
step 7 1
wait_for 120 copies 1.0.0
wait_for 60 answers "1.0.0 first"
ok "it goes back to an older version"

echo 'PASSWORD=second' > "$HOME/my-app.env"
step 3 2
step 7 3
wait_for 120 answers "1.0.0 second"
ok "a changed password arrives after the restart"

# The monitoring. In the place of the address outside of the cluster, a small web server writes down who calls. There is no mail server,
# so Alertmanager complains that it cannot send the mail, and names the alert.
kubectl create namespace receiver > /dev/null
kubectl create deployment receiver -n receiver --image=busybox:1.38.0 -- httpd -f -vv -p 8080 > /dev/null
kubectl expose deployment receiver -n receiver --port 8080 > /dev/null
step 8 1
grep -q 'https://hc-ping.com/YOUR-ID' "$HOME/my-app/monitoring.yaml" || die "the settings have no address outside of the cluster"
sed -i -e 's|https://hc-ping.com/YOUR-ID|http://receiver.receiver:8080/alive|' -e 's|smtp.example.com:587|127.0.0.1:9|' "$HOME/my-app/monitoring.yaml"
echo mail-password > "$HOME/alert-mail"
step 8 2
[ "$(kubectl get secret alert-mail -n monitoring -o 'jsonpath={.data.password}' | base64 -d)" = mail-password ] || die "the password did not arrive"
called() { grep -q 'POST /alive' <<< "$(kubectl logs -n receiver deployment/receiver)"; }
wait_for 240 called
ok "the monitoring calls the address outside of the cluster"
rules() { grep -q '"AppDown"' <<< "$(kubectl get --raw /api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1/rules)"; }
wait_for 240 rules
ok "Prometheus has the alerts of the application"
step 8 3
sent() { grep 'receiver=people' <<< "$(kubectl logs -n monitoring alertmanager-monitoring-kube-prometheus-alertmanager-0 -c alertmanager)" | grep -c 'alertname=.*Test'; }
wait_for 120 sent
ok "an alert goes to the mail account"

step 11 1
[ -z "$(kubectl get deployment,service,hpa -n my-app -o name)" ] || die "something is left after the removal"
kubectl get secret my-app -n my-app > /dev/null
ok "removed, and the passwords are still there"

# A new block on the page without a test must not go unnoticed.
all=$(awk '/^## / { step = $2; count = 0 } /^```bash/ { print step "." ++count }' "$page" | sort)
missing=$(comm -23 <(echo "$all") <(printf '%s\n' "${ran[@]}" | sort -u))
[ -z "$missing" ] || die "nothing has run these blocks: $missing"
ok "every block of commands has run, except for those marked as text: the image, and the private registry"
