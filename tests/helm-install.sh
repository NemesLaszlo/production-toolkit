#!/usr/bin/env bash
# Installs the Helm chart into a cluster, in a namespace that enforces the "restricted" Pod Security Standard:
# a web service (test, update of its configuration), one with storage (update, uninstall, data kept) and a job.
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
namespace=chart-test-$$
web_image=(--set image.repository=nginxinc/nginx-unprivileged --set image.tag=1.31-alpine)
shell_image=(--set image.repository=busybox --set image.tag=1.38.0 --set podSecurityContext.runAsUser=10001)
work=$(mktemp -d)

k() { kubectl --context "$context" -n "$namespace" "$@"; }
h() { helm --kube-context "$context" -n "$namespace" "$@"; }

cleanup() {
    kubectl --context "$context" delete namespace "$namespace" --wait=false > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

expect() { # <description> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$2', got '$3'"; return 1; fi
}

# Asks through the Service, from the newest pod: after an update, the old ones are still shutting down.
page() {
    k exec "$(k get pods -l app.kubernetes.io/instance=web --sort-by=.metadata.creationTimestamp -o name | tail -n 1)" -- \
        wget -q -O - http://web/
}

test_web() {
    local install=(h upgrade --install web "$chart" "${web_image[@]}" --set replicas=2 --set probes.readinessPath=/ --wait --timeout 150s)
    "${install[@]}" --set-string 'configFiles./usr/share/nginx/html/index\.html=one' > /dev/null
    expect "web: two pods are ready" 2 "$(k get deployment web -o 'jsonpath={.status.readyReplicas}')"
    expect "web: serves the config file" one "$(page)"
    h test web > /dev/null
    echo "ok    web: helm test"
    "${install[@]}" --set-string 'configFiles./usr/share/nginx/html/index\.html=two' > /dev/null
    k rollout status deployment/web --timeout 60s > /dev/null
    expect "web: serves the changed file after an update" two "$(page)"
    h rollback web --wait --timeout 90s > /dev/null
    k rollout status deployment/web --timeout 60s > /dev/null
    expect "web: serves the first file after a rollback" one "$(page)"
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

kubectl --context "$context" create namespace "$namespace" > /dev/null
kubectl --context "$context" label namespace "$namespace" pod-security.kubernetes.io/enforce=restricted > /dev/null

# The releases do not depend on each other. "set -e" does not work inside "if" or "||", so each part gets its own shell.
parts=(web data job root_refused)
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
