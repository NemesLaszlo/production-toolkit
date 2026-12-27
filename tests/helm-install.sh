#!/usr/bin/env bash
# Installs the Helm chart into a cluster, in a namespace made of kubernetes/namespace: restricted Pod Security, a quota
# and closed network. Helm works with the rights of the "deployer" from there, and not as an administrator.
# A web service (test, update of its configuration), one with storage (update, uninstall, data kept), a job, and one that
# kubernetes/deploy.sh installs, updates, brings back and removes.
# Usage:  kind create cluster && bash tests/helm-install.sh
# It only runs against a kind cluster. For another one, name its kubectl context: TEST_CONTEXT=<name> bash tests/helm-install.sh
# shellcheck disable=SC2329  # the functions are called by name, "test_$part", and by the trap
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /data alone

context=$(kubectl config current-context)
if [[ "$context" != kind-* && "$context" != "${TEST_CONTEXT:-}" ]]; then
    echo "The current kubectl context is '$context', which is not a kind cluster. Set TEST_CONTEXT=$context if you mean it." >&2
    exit 1
fi

chart=helm/service
namespace=chart-test-$$-$RANDOM
web_image=(--set image.repository=nginx/nginx-unprivileged --set image.tag=1.31-alpine)
shell_image=(--set image.repository=busybox --set image.tag=1.38.0 --set podSecurityContext.runAsUser=10001)
work=$(mktemp -d)
# Git Bash on Windows: kubectl and helm do not know the path /tmp.
if command -v cygpath > /dev/null; then work=$(cygpath -m "$work"); fi

k() { kubectl --context "$context" -n "$namespace" "$@"; }
h() { helm --kubeconfig "$work/deployer" -n "$namespace" "$@"; }

cleanup() {
    kubectl --context "$context" delete namespace "$namespace" --wait=false > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

expect() { # <description> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$2', got '$3'"; return 1; fi
}

# Asks through the Service, from the newest pod. Right after an update, the Service may still lead to an old pod for a
# moment, so it asks again until the answer is the expected one.
page() { # <expected>
    local answer
    for _ in {1..15}; do
        answer=$(ask)
        [ "$answer" != "$1" ] || break
        sleep 1
    done
    echo "$answer"
}
ask() {
    k exec "$(k get pods -l app.kubernetes.io/instance=web --sort-by=.metadata.creationTimestamp -o name | tail -n 1)" -- \
        wget -q -O - http://web/
}

test_web() {
    # The namespace is closed, so the chart has to open the port.
    local install=(h upgrade --install web "$chart" "${web_image[@]}" --set networkPolicy.enabled=true --set replicas=2 --set probes.readinessPath=/ --wait --timeout 150s)
    "${install[@]}" --set-string 'configFiles./usr/share/nginx/html/index\.html=one' > /dev/null
    expect "web: two pods are ready" 2 "$(k get deployment web -o 'jsonpath={.status.readyReplicas}')"
    expect "web: serves the config file" one "$(page one)"
    h test web > /dev/null
    echo "ok    web: helm test"
    "${install[@]}" --set-string 'configFiles./usr/share/nginx/html/index\.html=two' > /dev/null
    k rollout status deployment/web --timeout 60s > /dev/null
    expect "web: serves the changed file after an update" two "$(page two)"
    h rollback web --wait --timeout 90s > /dev/null
    k rollout status deployment/web --timeout 60s > /dev/null
    expect "web: serves the first file after a rollback" one "$(page one)"
}

test_data() {
    local install=(h upgrade --install data "$chart" "${shell_image[@]}" --set persistence.enabled=true --set service.enabled=false
        --set terminationGracePeriodSeconds=6 --set 'command={sh,-c,date >> /data/starts; exec sleep 3600}' --wait --timeout 150s)
    "${install[@]}" > /dev/null
    "${install[@]}" --set 'env[0].name=CHANGED' --set-string 'env[0].value=1' > /dev/null
    k rollout status deployment/data --timeout 60s > /dev/null
    expect "data: is still there after an update" 2 "$(k exec deployment/data -- sh -c 'wc -l < /data/starts')"
    h uninstall data --wait > /dev/null
    expect "data: the claim survives an uninstall" data "$(k get pvc data -o 'jsonpath={.metadata.name}')"
}

# deploy <description> <exit code> <part of the output> <argument>...
deploy() {
    local description=$1 code=$2 part=$3 output status=0
    shift 3
    output=$(KUBECONFIG=$work/deployer ./kubernetes/deploy.sh "$1" shop -n "$namespace" --yes "${@:2}" 2>&1) || status=$?
    if [ "$status" -ne "$code" ] || [[ "$output" != *"$part"* ]]; then
        echo "FAIL  deploy.sh $description: exit code $status, output: $output"
        return 1
    fi
    echo "ok    deploy.sh $description"
}
shop_image() { k get deployment shop -o 'jsonpath={.spec.template.spec.containers[0].image} {.status.availableReplicas}'; }

test_deploy() {
    cat > "$work/shop.yaml" << 'EOF'
image: { repository: busybox }
command: [sh, -c, "date >> /data/starts; mkdir /tmp/www; echo ok > /tmp/www/health; exec httpd -f -p 8080 -h /tmp/www"]
podSecurityContext: { runAsUser: 10001 }
envFromSecrets: [shop]
probes: { readinessPath: /health }
networkPolicy: { enabled: true }
persistence: { enabled: true }
terminationGracePeriodSeconds: 6
EOF
    deploy "refuses to install without the Secret" 2 "There is no Secret shop" install 1.37.0 -f "$work/shop.yaml"
    expect "deploy.sh: and has installed nothing" "" "$(k get deployment shop --ignore-not-found -o name)"
    k create secret generic shop --from-literal=PASSWORD=test > /dev/null
    deploy "installs" 0 "shop 1.37.0 is installed" install 1.37.0 -f "$work/shop.yaml"
    deploy "updates with the values it has" 0 "shop 1.38.0 is installed" update 1.38.0
    expect "deploy.sh: the new version runs" "busybox:1.38.0 1" "$(shop_image)"
    deploy "goes back from a version that does not exist" 1 "The image cannot be downloaded" update 1.38.999 --timeout 25s
    expect "deploy.sh: the version before runs" "busybox:1.38.0 1" "$(shop_image)"
    deploy "refuses what is over the quota" 2 "exceeded quota" update 1.38.0 -- --set service.type=LoadBalancer
    deploy "goes back to the version before" 0 "runs 1.37.0 again" back
    expect "deploy.sh: the first version runs" "busybox:1.37.0 1" "$(shop_image)"
    deploy "shows the status" 0 "All copies work." status
    # A claim that helm would delete: no update, no way back and no removal may do it.
    deploy "takes the mark from the claim" 0 "shop 1.38.0 is installed" update 1.38.0 -- --set persistence.keepOnUninstall=false
    deploy "refuses an update that would delete the claim" 2 "would delete the volume claim shop" update 1.38.0 -- --set persistence.enabled=false
    deploy "refuses to uninstall with the claim" 2 "this would delete the data of shop" uninstall
    deploy "sets the mark again" 0 "shop 1.38.0 is installed" update 1.38.0 -- --set persistence.keepOnUninstall=true
    deploy "uninstalls" 0 "Its data is in the volume claim shop" uninstall
    expect "deploy.sh: the volume claim is still there" shop "$(k get pvc shop -o 'jsonpath={.metadata.name}')"
}

test_job() {
    h install job "$chart" "${shell_image[@]}" --set 'schedule=0 3 1 1 *' --set 'command={sh,-c,echo done > /tmp/x && cat /tmp/x}' > /dev/null
    k create job --from=cronjob/job job-manual > /dev/null
    k wait --for=condition=complete job/job-manual --timeout 120s > /dev/null
    expect "job: runs and writes to /tmp" "done" "$(k logs job/job-manual)"
}

test_root_refused() {
    # An image that runs as root must not start. The chart keeps the refusal, whatever the namespace allows.
    h install root "$chart" --set image.repository=busybox --set image.tag=1.38.0 --set 'command={sleep,infinity}' --set service.enabled=false > /dev/null
    local reason=''
    for _ in {1..60}; do
        reason=$(k get pods -l app.kubernetes.io/instance=root -o 'jsonpath={.items[*].status.containerStatuses[0].state.waiting.reason}')
        [ "$reason" != CreateContainerConfigError ] || break
        sleep 1
    done
    expect "root: an image that runs as root is refused" CreateContainerConfigError "$reason"
}

test_rights() {
    local account=system:serviceaccount:$namespace:deployer
    expect "rights: the deployer cannot open a shell in a pod" no "$(k auth can-i create pods --subresource=exec --as "$account" || true)"
    expect "rights: the deployer cannot change the quota" no "$(k auth can-i update resourcequotas --as "$account" || true)"
    expect "rights: the deployer has no rights elsewhere" no \
        "$(kubectl --context "$context" -n default auth can-i list pods --as "$account" || true)"
}

test_closed() {
    # A pod that no policy opens. Not even a neighbour reaches it. kind enforces this, but not on every kernel (Docker
    # Desktop with WSL): then this test fails, although the policy is right.
    h install closed "$chart" "${web_image[@]}" --set replicas=2 --wait --timeout 150s > /dev/null
    local answer=open pods
    read -ra pods <<< "$(k get pods -l app.kubernetes.io/instance=closed -o 'jsonpath={range .items[*]}{.metadata.name} {.status.podIP} {end}')"
    k exec "${pods[0]}" -- wget -q -T 5 -O /dev/null http://127.0.0.1:8080/
    k exec "${pods[0]}" -- wget -q -T 5 -O /dev/null "http://${pods[3]}:8080/" 2> /dev/null || answer=closed
    expect "closed: nobody reaches a pod without a policy of its own" closed "$answer"
}

kubectl kustomize kubernetes/namespace | sed "s/my-app/$namespace/" | kubectl --context "$context" apply -f - > /dev/null
kubectl --context "$context" config view --raw --minify --flatten > "$work/deployer"
kubectl --kubeconfig "$work/deployer" config set-credentials deployer --token "$(k create token deployer --duration=1h)" > /dev/null
kubectl --kubeconfig "$work/deployer" config set-context --current --user deployer > /dev/null

# The releases do not depend on each other. "set -e" does not work inside "if" or "||", so each part gets its own shell.
parts=(web data deploy job root_refused rights closed)
pids=()
for part in "${parts[@]}"; do
    (set -e; "test_$part") > "$work/$part" 2>&1 &
    pids+=($!)
done

status=0
for i in "${!parts[@]}"; do
    if ! wait "${pids[$i]}"; then
        status=1
        echo "FAIL  ${parts[$i]}: stopped after the lines above" >> "$work/${parts[$i]}"
    fi
    cat "$work/${parts[$i]}"
done
if [ "$status" -ne 0 ]; then
    k get all,pvc
    k get events --sort-by=.lastTimestamp | tail -n 25
fi
exit "$status"
