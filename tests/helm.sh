#!/usr/bin/env bash
# Checks the Helm chart without a cluster: lint, the rendered objects, the refusals, and the Kubernetes schemas.
# Usage:  bash tests/helm.sh
# Needs helm (3 or 4) and Docker. KUBE_VERSIONS="1.30.0 1.35.0" chooses the Kubernetes versions to validate against.
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /tmp alone

chart=helm/service
fixtures=(minimal full persistence job worker)
read -ra kube_versions <<< "${KUBE_VERSIONS:-1.30.0 1.35.0}"
kubeconform=ghcr.io/yannh/kubeconform:v0.8.0
# Gateway API is not part of Kubernetes, so its schema comes from a catalogue, at a fixed commit.
crd_schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/949aa8790a8382b195262b7b0655f7c91989fb62/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
passed=0
failed=0

ok() { passed=$((passed + 1)); echo "ok    $1"; }
not_ok() { failed=$((failed + 1)); echo "FAIL  $1${2:+: $2}"; }

render() { helm template demo "$chart" --kube-version 1.35.0 "$@"; }

# expect <description> <file> <extended regular expression>...    every expression is in the file
expect() {
    local description=$1 file=$2 pattern
    shift 2
    for pattern in "$@"; do
        if ! grep -Eq -- "$pattern" "$file"; then
            not_ok "$description" "not found: $pattern"
            return
        fi
    done
    ok "$description"
}

# expect_kinds <fixture> <kind>...    exactly these objects are created, "helm test" pod left out
expect_kinds() {
    local fixture=$1 actual wanted
    shift
    actual=$(sed -n 's/^kind: //p' "$work/$fixture.yaml" | grep -vx Pod | sort | tr '\n' ' ')
    wanted=$(printf '%s\n' "$@" | sort | tr '\n' ' ')
    if [ "$actual" = "$wanted" ]; then ok "$fixture creates: $actual"; else not_ok "$fixture creates: $wanted" "got: $actual"; fi
}

# refuse <description> <part of the message> <helm argument>...
refuse() {
    local description=$1 message=$2 output
    shift 2
    if output=$(render -f tests/helm/minimal.yaml "$@" 2>&1); then
        not_ok "refuses $description" "it was accepted"
    elif grep -Fqi -- "$message" <<< "$output"; then
        ok "refuses $description"
    else
        not_ok "refuses $description" "another message: $output"
    fi
}

for fixture in "${fixtures[@]}"; do
    if output=$(helm lint "$chart" --strict -f "tests/helm/$fixture.yaml" 2>&1); then ok "lint $fixture"; else not_ok "lint $fixture" "$output"; fi
    if ! render -f "tests/helm/$fixture.yaml" > "$work/$fixture.yaml" 2> "$work/error"; then
        not_ok "render $fixture" "$(cat "$work/error")"
    fi
done

# The network is slow, not the check: one container for each Kubernetes version, at the same time as the rest.
pids=()
for version in "${kube_versions[@]}"; do
    cat "$work"/{minimal,full,persistence,job,worker}.yaml |
        docker run --rm -i "$kubeconform" -strict -summary -kubernetes-version "$version" \
            -schema-location default -schema-location "$crd_schemas" > "$work/kubeconform-$version" 2>&1 &
    pids+=($!)
done

expect_kinds minimal Deployment Service ServiceAccount
expect_kinds full ConfigMap Deployment HTTPRoute HorizontalPodAutoscaler Ingress NetworkPolicy PersistentVolumeClaim \
    PodDisruptionBudget Service ServiceAccount
expect_kinds persistence Deployment PersistentVolumeClaim Service ServiceAccount
expect_kinds job CronJob NetworkPolicy ServiceAccount
expect_kinds worker Deployment PodDisruptionBudget

expect "minimal is restricted" "$work/minimal.yaml" 'runAsNonRoot: true' 'readOnlyRootFilesystem: true' \
    'allowPrivilegeEscalation: false' 'type: RuntimeDefault' '^ +- ALL' 'automountServiceAccountToken: false' 'mountPath: /tmp'
expect "minimal updates without a gap" "$work/minimal.yaml" 'type: RollingUpdate' 'maxUnavailable: 0'
expect "the port is checked when no path is set" "$work/minimal.yaml" 'tcpSocket:'
expect "paths become HTTP probes" "$work/full.yaml" 'path: "/ready"' 'path: "/live"'
expect "the digest is part of the image" "$work/full.yaml" 'app:1\.2\.3@sha256:0123'
expect "braces in a config file are left alone" "$work/full.yaml" 'app_appsettings\.json: .*\{\{ braces \}\}'
expect "one-pod storage stops the old pod first" "$work/persistence.yaml" 'type: Recreate'
expect "the data survives an uninstall" "$work/persistence.yaml" 'helm.sh/resource-policy: keep'
expect "a job uses the existing claim" "$work/job.yaml" 'claimName: backups' 'timeZone: "Europe/Budapest"' 'restartPolicy: Never'
if grep -q 'tcpSocket\|containerPort\|preStop' "$work/worker.yaml"; then
    not_ok "a worker has no port and no probe"
else
    ok "a worker has no port and no probe"
fi

render -f tests/helm/full.yaml --set-string 'configFiles./app/appsettings\.json=changed' > "$work/changed.yaml"
if [ "$(grep checksum/config "$work/full.yaml")" != "$(grep checksum/config "$work/changed.yaml")" ]; then
    ok "a changed config file restarts the pods"
else
    not_ok "a changed config file restarts the pods"
fi

refuse "no image" "image.repository is empty" --set image.repository=
refuse "no version" "Set a fixed version" --set image.tag=
refuse "one-pod storage with replicas" "but replicas is 2" --set persistence.enabled=true,replicas=2
refuse "one-pod storage with autoscaling" "autoscaling is on" --set persistence.enabled=true,autoscaling.enabled=true
refuse "data in a folder that is emptied" "writablePaths" --set persistence.enabled=true,persistence.mountPath=/tmp
refuse "a job with an Ingress" "job without a Service" --set 'schedule=0 3 * * *,ingress.enabled=true,ingress.host=a.example'
refuse "an Ingress without a Service" "service.enabled is false" --set service.enabled=false,ingress.enabled=true,ingress.host=a.example
refuse "an Ingress without a host" "ingress.host is empty" --set ingress.enabled=true
refuse "a route without a Gateway" "httpRoute.parentRefs is empty" --set httpRoute.enabled=true
refuse "a pre-stop wait over the stop time" "must be shorter" --set preStopSeconds=30
refuse "autoscaling limits the wrong way round" "larger than" --set autoscaling.enabled=true,autoscaling.maxReplicas=1
refuse "an unknown key" "replicaCount" --set replicaCount=2
refuse "an unknown key inside a section" "pullpolicy" --set image.pullpolicy=Always
refuse "a text where a number belongs" "replicas" --set-string replicas=2
refuse "a variable that is a number" "env" --set 'env[0].name=A,env[0].value=1'
refuse "a relative path for a config file" "configFiles" --set 'configFiles.app\.json=x'
refuse "a schedule that is no cron expression" "schedule" --set schedule=daily

for i in "${!pids[@]}"; do
    version=${kube_versions[$i]}
    if wait "${pids[$i]}"; then
        ok "Kubernetes $version: $(tail -n 1 "$work/kubeconform-$version")"
    else
        not_ok "Kubernetes $version" "$(cat "$work/kubeconform-$version")"
    fi
done

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
