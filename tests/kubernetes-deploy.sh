#!/usr/bin/env bash
# Tests kubernetes/deploy.sh with a helm and a kubectl that only write down how they were called, and answer as the test says.
# Needs nothing but Bash and the usual tools. tests/helm-install.sh does the same with a real cluster.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
export PATH="$work/bin:$PATH" CALLS="$work/calls" STATE="$work/state"

# What they answer is in files in $STATE. A file with the ending .fail is an error.
cat > "$work/bin/answer" << 'EOF'
answer() { # <file> <what it says when there is no such file>
    if [ -f "$STATE/$1.fail" ]; then cat "$STATE/$1.fail" >&2; exit 1; fi
    if [ -f "$STATE/$1" ]; then cat "$STATE/$1"; else printf '%s\n' "$2"; fi
}
EOF
cat > "$work/bin/kubectl" << 'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/answer"
echo "kubectl $*" >> "$CALLS"
case " $* " in
    *" config current-context "*) answer context kind-a ;;
    *" config get-contexts "*) answer contexts kind-a ;;
    *" version "*)
        server=$(answer server v1.36.4) || exit 1
        printf 'clientVersion:\n  gitVersion: v1.36.0\nserverVersion:\n  gitVersion: %s\n' "$server" ;;
    *" get namespace "*) answer namespace restricted ;;
    *" get secret "*) answer "secret-$7" PASSWORD ;;
    *" get gateways."*) answer gateway public ;;
    *" get pvc "*) answer pvc my-app ;;
    *" get pods "*phase*) answer test-pod "" ;;
    *" get deployment "*jsonpath*) answer copies "2 2" ;;
    # The first question is the one before the change.
    *" get events "*)
        file=events-before
        [ ! -f "$STATE/asked-for-events" ] || file=events
        touch "$STATE/asked-for-events"
        [ ! -f "$STATE/$file" ] || cat "$STATE/$file" ;;
    *" get cronjob "*"-o name"*) answer cronjob "" ;;
    *" --dry-run=server "*) [ ! -f "$STATE/objects.fail" ] || answer objects ;;
esac
EOF
cat > "$work/bin/helm" << 'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/answer"
echo "helm $*" >> "$CALLS"
case " $* " in
    " version "*) answer helm-version v4.3.3 ;;
    *" history "*" --max 1 "*)
        [ ! -f "$STATE/release.fail" ] || answer release
        [ -f "$STATE/release" ] || { echo "Error: release: not found" >&2; exit 1; }
        cat "$STATE/release" ;;
    *" history "*) answer history "" ;;
    *" get values "*) answer values "from: release" ;;
    # Each revision has the objects in the file with its number, or the same as all the others.
    *" get manifest "*) if [ -f "$STATE/objects-$9" ]; then cat "$STATE/objects-$9"; else answer rendered; fi ;;
    *" template "*) answer rendered ;;
    *" --dry-run"*)
        [ ! -f "$STATE/dry-run.fail" ] || answer dry-run
        [ ! -f "$STATE/dry-run" ] || { echo MANIFEST:; cat "$STATE/dry-run"; echo NOTES:; } ;;
    *" upgrade "*)
        # The real one listens to INT, and this one has to as well, although it was started without.
        [ ! -f "$STATE/slow" ] || exec env --default-signal=INT "$(dirname "$0")/slow-upgrade"
        [ ! -f "$STATE/release-after" ] || cp "$STATE/release-after" "$STATE/release"
        [ -f "$STATE/release" ] || [ -f "$STATE/no-answer" ] || printf -- '- chart: service-1.0.0\n  revision: 1\n  status: deployed\n' > "$STATE/release"
        [ ! -f "$STATE/cluster-gone" ] || cp "$STATE/cluster-gone" "$STATE/release.fail"
        answer upgrade ;;
    *" rollback "* | *" uninstall "*)
        # The real one ends at once from a signal, and so does this one, unless somebody protects it.
        [ ! -f "$STATE/slow" ] || sleep 2
        [ ! -f "$STATE/cluster-gone" ] || cp "$STATE/cluster-gone" "$STATE/release.fail"
        answer change ""
        echo "it was finished" >> "$CALLS" ;;
    *" test "*) answer test ;;
esac
EOF
cat > "$work/bin/slow-upgrade" << 'EOF'
#!/usr/bin/env bash
trap 'echo "helm was asked to stop" >> "$CALLS"
    if [ -f "$STATE/release-after" ]; then cp "$STATE/release-after" "$STATE/release"; fi
    if [ -f "$STATE/release" ]; then echo "Error: UPGRADE FAILED: context canceled" >&2
    else echo "Error: release my-app failed, and has been uninstalled due to rollback-on-failure being set: context canceled" >&2; fi
    exit 1' INT
for _ in {1..80}; do sleep 0.1; done
[ ! -f "$STATE/release-after" ] || cp "$STATE/release-after" "$STATE/release"
EOF
chmod +x "$work/bin/helm" "$work/bin/kubectl" "$work/bin/slow-upgrade"

release() { # <revision> <status> [<chart>]
    printf -- '- app_version: ""\n  chart: %s\n  description: Upgrade complete\n  revision: %s\n  status: %s\n' "${3:-service-1.0.0}" "$1" "$2"
}

# A new cluster for each test, in which everything is right and nothing is installed.
reset() {
    rm -rf "$STATE"
    mkdir "$STATE"
    cat > "$STATE/rendered" << 'EOF'
---
# Source: service/templates/workload/deployment.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
spec:
  template:
    spec:
      imagePullSecrets:
        - name: my-registry
      containers:
        - name: app
          image: "ghcr.io/me/my-app:1.2.3"
          env:
            - name: PASSWORD
              valueFrom:
                secretKeyRef:
                  key: PASSWORD
                  name: my-app
          envFrom:
            - secretRef:
                name: maybe
                optional: true
      volumes:
        - name: tls
          secret:
            secretName: my-tls
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: my-app
spec:
  parentRefs:
    - name: public
      namespace: gateways
EOF
}
echo "a: 1" > "$work/one.yaml"
echo "a: 2" > "$work/two.yaml"

passed=0
failed=0
ok() { passed=$((passed + 1)); echo "ok    $1"; }
not_ok() { failed=$((failed + 1)); echo "FAIL  $1: $2"; }

# deploy <description> <exit code> <part of the output> <argument>...
deploy() {
    local description=$1 code=$2 part=$3 output status=0
    shift 3
    : > "$CALLS"
    OUTPUT=""
    output=$(./kubernetes/deploy.sh "$@" 2>&1 < /dev/null) || status=$?
    OUTPUT=$output
    # An error of Bash itself, such as "deploy.sh: line 12: ...", is always wrong.
    if [ "$status" -eq "$code" ] && [[ "$output" == *"$part"* && "$output" != *"deploy.sh: line "* ]]; then
        ok "$description"
    else
        not_ok "$description" "exit code $status, output: $output"
    fi
}
# called <description> <extended regular expression>    one of the calls looks like this
called() { if grep -Eq -- "$2" "$CALLS"; then ok "$1"; else not_ok "$1" "$(cat "$CALLS")"; fi; }
not_called() { if grep -Eq -- "$2" "$CALLS"; then not_ok "$1" "$(cat "$CALLS")"; else ok "$1"; fi; }
# Every call that is not a trial counts.
nothing_changed() {
    local calls
    calls=$(grep -E '^(helm|kubectl) .* (upgrade|rollback|uninstall|install|test|create|replace|apply|delete|patch) ' "$CALLS" | grep -v -e ' --dry-run') || true
    if [ -z "$calls" ]; then ok "  and nothing was changed"; else not_ok "  and nothing was changed" "$calls"; fi
}
says_not() { # <description> <part that the last output must not have>
    if [[ "$OUTPUT" != *"$2"* ]]; then ok "$1"; else not_ok "$1" "$OUTPUT"; fi
}
says() { if [[ "$OUTPUT" == *"$2"* ]]; then ok "$1"; else not_ok "$1" "$OUTPUT"; fi; }

# interrupt <description> <exit code> <part of the output> <call to wait for> <argument>...
# Sends INT to all processes, as Ctrl+C in a terminal does, or another $SIGNAL, when this call was made. With $AGAIN twice.
interrupt() {
    local description=$1 code=$2 part=$3 call=$4 status=0 pid
    shift 4
    : > "$CALLS"
    set -m
    ./kubernetes/deploy.sh "$@" > "$work/output" 2>&1 < /dev/null &
    pid=$!
    set +m
    for _ in {1..300}; do ! grep -Eq -- "$call" "$CALLS" || break; sleep 0.1; done
    sleep 0.3
    kill "-${SIGNAL:-INT}" -- "-$pid"
    if [ -n "${AGAIN:-}" ]; then sleep 0.4; kill "-${SIGNAL:-INT}" -- "-$pid"; fi
    wait "$pid" || status=$?
    OUTPUT=$(cat "$work/output")
    if [ "$status" -eq "$code" ] && [[ "$OUTPUT" == *"$part"* && "$OUTPUT" != *"deploy.sh: line "* ]]; then
        ok "$description"
    else
        not_ok "$description" "exit code $status, output: $OUTPUT"
    fi
}

reset
deploy "help shows the commands" 0 "back NAME [REVISION]" help
deploy "refuses to run without a command" 2 "What should happen?"
deploy "refuses an unknown command" 2 "There is no command 'delpoy'" delpoy my-app
deploy "refuses to run without a name" 2 "Which application?" status
deploy "refuses a name with capital letters" 2 "cannot be a name" status MyApp
deploy "refuses to install without a version" 2 "Which version?" install my-app
for version in latest '1.4.0;id' whoami .4; do
    deploy "refuses the version $version" 2 "is not a version such as 1.4.0" update my-app "$version" --yes
done
deploy "refuses an unknown option" 2 "after two hyphens: -- --force" update my-app 1.2.3 --force
deploy "refuses a file that is not there" 2 "There is no file nope.yaml" update my-app 1.2.3 -f nope.yaml
deploy "refuses a version where none belongs" 2 "takes no version" status my-app 1.2.3
deploy "refuses a change when nobody is there and nobody named the cluster" 2 "--context kind-a, or add --yes" \
    install my-app 1.2.3 -f "$work/one.yaml"
nothing_changed
echo "error: context nope does not exist" > "$STATE/contexts.fail"
deploy "refuses a cluster that kubectl does not know" 2 "knows no cluster 'nope'" install my-app 1.2.3 -f "$work/one.yaml" --context nope
nothing_changed

reset
deploy "installs" 0 "is installed in the namespace my-app of kind-a" \
    install my-app 1.2.3 -f "$work/one.yaml" -f "$work/two.yaml" --context kind-a
called "  with the cluster, the files in their order, the version last, and a way back" \
    "^helm --kube-context kind-a -n my-app upgrade --install my-app .*/helm/service -f .*/one.yaml -f .*/two.yaml --set-string image.tag=1.2.3 --wait --rollback-on-failure --timeout 5m --description 1.2.3, by "
called "  after a trial" '^helm .* upgrade --install .* --dry-run=server '
called "  and tests it" '^helm .* test my-app '
called "  every question names the cluster and the namespace" '^kubectl --context kind-a -n my-app get secret my-app '
not_called "  no Secret is read, only the names of its keys" 'get secret .*-o (yaml|json)'
not_called "  a Secret that is optional does not matter" 'get secret maybe '

reset
touch "$STATE/no-answer"
deploy "installs, also when the cluster does not say the revision afterwards" 0 "(revision ?)" install my-app 1.2.3 -f "$work/one.yaml" --yes

reset
echo v3.12.0 > "$STATE/helm-version"
deploy "works with Helm 3" 0 "is installed" \
    install my-app 1.2.3 -f "$work/one.yaml" -n other --yes --timeout 90s -- --set a=b --history-max 5
called "  which calls the way back --atomic, and gets what comes after the hyphens" \
    '^helm --kube-context kind-a -n other upgrade .*/one.yaml --set a=b --set-string image.tag=1.2.3 --wait --atomic --timeout 90s .* --history-max 5$'
called "  only values go to helm template" '^helm .* template .* --set a=b --set-string image.tag=1.2.3$'
called "  its trial has no =server before 3.13" ' upgrade .* --dry-run -f '

reset
deploy "needs values the first time" 2 "so this needs its settings: -f values.yaml" install my-app 1.2.3 --yes
nothing_changed
release 4 deployed > "$STATE/release"
deploy "takes the values of the installed version when there is no -f" 0 "because there is no -f" update my-app 1.2.3 --yes
called "  from the release" ' upgrade --install my-app [^ ]+ -f [^ ]+/values.yaml --set-string image.tag=1.2.3 --wait'
deploy "check changes nothing" 0 "Nothing to fix." check my-app 1.2.3
nothing_changed

release 4 deployed nginx-18.1.0 > "$STATE/release"
deploy "leaves alone what comes from another chart" 2 "was installed from another chart: nginx-18.1.0" uninstall my-app --yes
nothing_changed

# problem <description> <file in $STATE> <its content> <part of the output> [<exit code>]
problem() {
    reset
    printf '%s\n' "$3" > "$STATE/$2"
    deploy "$1" "${5:-2}" "$4" install my-app 1.2.3 -f "$work/one.yaml" --yes
    [ "${5:-2}" -ne 2 ] || nothing_changed
}
missing() { echo "Error from server (NotFound): $1 \"x\" not found"; }
hidden() { echo "Error from server (Forbidden): $1 \"x\" is forbidden: User \"deployer\" cannot get resource \"$1\""; }
problem "refuses a cluster that does not answer" server.fail "dial tcp: i/o timeout" "The cluster kind-a does not answer"
problem "refuses a cluster without a version" server "" "does not say which version"
problem "refuses an old cluster" server v1.33.2 "needs 1.34 or later"
problem "says when a cluster gets no fixes any more" server v1.34.9 "LOOK The cluster has Kubernetes v1.34.9" 0
problem "refuses a namespace that is not there" namespace.fail "$(missing namespaces)" "apply -k"
problem "goes on when it may not see the namespace" namespace.fail "$(hidden namespaces)" "is installed" 0
problem "refuses a missing Secret" secret-my-app.fail "$(missing secrets)" "create secret generic my-app -n my-app"
problem "refuses a Secret without the key" secret-my-app OTHER "has no key PASSWORD"
problem "refuses a missing Secret that is mounted" secret-my-tls.fail "$(missing secrets)" "There is no Secret my-tls"
problem "refuses a missing login for the registry" secret-my-registry.fail "$(missing secrets)" "create secret docker-registry my-registry"
problem "refuses a missing Gateway" gateway.fail "$(missing gateways)" "no Gateway public in the namespace gateways"
problem "only mentions a Gateway that it may not see" gateway.fail "$(hidden gateways)" "LOOK This account may not see" 0
problem "refuses what the cluster refuses" objects.fail \
    'Error from server (Forbidden): services "my-app" is forbidden: exceeded quota: limits' "describe resourcequota"
problem "shows one line for each refusal" objects.fail \
    "$(printf 'Error from server (Invalid): spec.replicas is wrong\n\tthe details of it')" "spec.replicas is wrong"
says_not "  and not the lines below it, which begin with a tab" "the details of it"
problem "refuses pods that want too many rights" objects.fail \
    'Warning: would violate PodSecurity "restricted:latest": runAsNonRoot != true' "FIX  The namespace refuses the pods"
problem "refuses settings that do not fit to the chart" rendered.fail "Error: additional properties 'replicaCount' not allowed" "'replicaCount' not allowed"

reset
sed -i.bak 's/my-app:1.2.3/my-app:1.2.3@sha256:0123/' "$STATE/rendered"
deploy "refuses a digest that would win over the version" 2 "The values set image.digest" install my-app 1.2.3 -f "$work/one.yaml" --yes
nothing_changed
deploy "takes a digest that was given with the version" 0 "is installed" \
    install my-app 1.2.3 -f "$work/one.yaml" --yes -- --set image.digest=sha256:0123

reset
release 4 deployed > "$STATE/release"
release 6 deployed > "$STATE/release-after"
echo "Error: UPGRADE FAILED: context deadline exceeded" > "$STATE/upgrade.fail"
deploy "a version that does not come up ends with 1" 1 "The version before runs again" update my-app 1.2.3 --yes
release 4 deployed > "$STATE/release"
release 6 failed > "$STATE/release-after"
deploy "says when going back failed as well" 1 'ATTENTION: my-app is in the state "failed"' update my-app 1.2.3 --yes
rm "$STATE/release-after"
deploy "helm that refuses at once ends with 2" 2 "Helm refused it, and nothing was changed" update my-app 1.2.3 --yes

# The first installation
reset
echo "Error: admission webhook denied the request" > "$STATE/upgrade.fail"
touch "$STATE/no-answer"
deploy "a first installation that helm refuses at once ends with 2" 2 "Helm refused it, and nothing was changed" install my-app 1.2.3 -f "$work/one.yaml" --yes
says "  and says why" "admission webhook denied the request"
says_not "  and not that something was removed" "removed again"
echo "Error: release my-app failed, and has been uninstalled due to rollback-on-failure being set: context deadline exceeded" > "$STATE/upgrade.fail"
event() { printf '2026-10-01T10:00:00Z   1   %s   %s   %s\n' "$1" "$2" "$3"; }
event my-app-1-a FailedMount "no volume" > "$STATE/events"
rm "$STATE/asked-for-events"
deploy "one that did not come up ends with 1" 1 "was removed again" install my-app 1.2.3 -f "$work/one.yaml" --yes
says "  and shows the events, when there were none before" "FailedMount no volume"
event other-1-b Unhealthy "old" > "$STATE/events-before"
event other-1-b Unhealthy "old" >> "$STATE/events"
rm "$STATE/asked-for-events"
deploy "the same when there was one of something else" 1 "FailedMount no volume" install my-app 1.2.3 -f "$work/one.yaml" --yes
event my-app-1-a FailedMount "no volume" >> "$STATE/events-before"
rm "$STATE/asked-for-events"
deploy "an event of an attempt before" 1 "was removed again" install my-app 1.2.3 -f "$work/one.yaml" --yes
says_not "  is not shown" "FailedMount"

reset
release 4 deployed > "$STATE/release"
echo "Error: pod my-app-test failed" > "$STATE/test.fail"
echo "my-app-test|Failed| " > "$STATE/test-pod"
deploy "a version that does not answer ends with 1" 1 "does not answer through its Service" update my-app 1.2.3 --yes
called "  and helm goes back to the version before" ' rollback my-app 4 --wait'

reset
release 5 deployed > "$STATE/release"
history() { # <revision> <status> <description>
    printf -- '- app_version: ""\n  chart: service-1.0.0\n  description: %s\n  revision: %s\n  status: %s\n' "$3" "$1" "$2"
}
{ history 1 superseded "1.0, by me"; history 2 failed "Upgrade failed"; history 3 deployed "Rollback to 1"; } > "$STATE/history"
deploy "back skips a version that failed, and the one that runs" 2 "no other version" back my-app --yes
nothing_changed
{
    history 1 superseded "1.0, by me"
    history 2 failed "Upgrade failed"
    history 3 superseded "Rollback to 1"
    history 4 superseded "1.2, by me"
    history 5 deployed "1.3, by me"
} > "$STATE/history"
deploy "back goes to the last one that worked" 0 "runs 1.2.3 again" back my-app --yes
called "  which is revision 4" ' rollback my-app 4 --wait'
deploy "back goes to a revision by its number" 0 "runs 1.2.3 again" back my-app 3 --yes
called "  which is revision 3" ' rollback my-app 3 --wait'
for revision in v3 0 00; do
    deploy "refuses the revision $revision" 2 "is not a revision" back my-app "$revision" --yes
    nothing_changed
done

# back_from <description> <revision it has to choose, or nothing> <line of the history>...    as: <status> <description>
back_from() {
    local description=$1 wanted=$2 line number=0 status
    shift 2
    reset
    for line in "$@"; do
        number=$((number + 1)) status=${line%% *}
        history "$number" "$status" "${line#* }" >> "$STATE/history"
    done
    release "$number" "$status" > "$STATE/release"
    if [ -n "$wanted" ]; then
        deploy "$description" 0 "runs 1.2.3 again" back my-app --yes
        called "  which is revision $wanted" " rollback my-app $wanted --wait"
    else
        deploy "$description" 2 "no other version" back my-app --yes
        nothing_changed
    fi
}
back_from "back from an update that was killed goes to the version that ran" 2 "superseded 1.0" "deployed 1.1" "pending-upgrade 1.2"
back_from "back from an update that failed goes to the version that ran" 1 "deployed 1.0" "failed 1.1"
back_from "back from a way back that was killed goes to the last one that worked" 2 "superseded 1.0" "deployed 1.1" "pending-rollback Rollback to 1"
back_from "and to the newest one, when helm has marked none as running" 2 "superseded 1.0" "superseded 1.1" "failed 1.2"
back_from "back does not return to a version that was taken back" 1 "superseded 1.0" "superseded 1.1" "superseded 1.2" "deployed Rollback to 2"
back_from "back does not return to a version that did not answer" "" "superseded 1.0" "superseded 1.1" "deployed Rollback to 1"
back_from "back after 'back' and 'back 3' goes to version 2 again, which ran fine" 4 \
    "superseded 1.0" "superseded 1.1" "superseded 1.2" "superseded Rollback to 2" "deployed Rollback to 3"
says "  and says how to choose another" "Another version: find its number with ./kubernetes/deploy.sh history my-app"
back_from "back after 'back' twice and 'back 3' goes to the one that ran before" 5 \
    "superseded 1.0" "superseded 1.1" "superseded 1.2" "superseded Rollback to 2" "superseded Rollback to 1" "deployed Rollback to 3"
back_from "back returns to a version that was installed again later" 4 "superseded 1.0" "superseded 1.1" "superseded Rollback to 1" "superseded 1.1" "deployed 1.2"

reset
release 1 pending-install > "$STATE/release"
history 1 pending-install "Initial install underway" > "$STATE/history"
deploy "back after a first installation that was killed says what helps" 2 "Instead: ./kubernetes/deploy.sh uninstall my-app" back my-app --yes
nothing_changed
echo "Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress" > "$STATE/dry-run.fail"
deploy "and so does install" 2 "When none is running: ./kubernetes/deploy.sh uninstall my-app" install my-app 1.2.3 -f "$work/one.yaml" --yes
nothing_changed
release 2 pending-upgrade > "$STATE/release"
deploy "after an update that was killed it is back" 2 "When none is running: ./kubernetes/deploy.sh back my-app" update my-app 1.2.3 --yes
nothing_changed

reset
release 5 deployed > "$STATE/release"
deploy "uninstall says where the data is" 0 "Its data is in the volume claim my-app" uninstall my-app --yes
called "  and uninstalls" ' uninstall my-app --wait'
claim() { # <name> [keep]
    printf -- '---\nkind: PersistentVolumeClaim\nmetadata:\n  name: %s\n' "$1"
    [ -z "${2:-}" ] || printf '  annotations:\n    # Why\n    helm.sh/resource-policy: keep\n'
}
claim my-app keep >> "$STATE/rendered"
deploy "uninstall removes what keeps its claim" 0 "was removed" uninstall my-app --yes
claim more >> "$STATE/rendered"
deploy "uninstall refuses to delete data" 2 "this would delete the data" uninstall my-app --yes
nothing_changed
echo "Error: the server is currently unable to handle the request" > "$STATE/rendered.fail"
deploy "uninstall stops when it cannot see whether there is data" 2 "nobody knows whether this would delete data" uninstall my-app --yes
nothing_changed

# with_claims <objects in the installed version> <objects in the next one>
with_claims() {
    reset
    release 4 deployed > "$STATE/release"
    history 4 deployed 1.0 > "$STATE/history"
    { cat "$STATE/rendered"; printf '%s\n' "$1"; } > "$STATE/objects-4"
    printf '%s\n' "$2" >> "$STATE/rendered"
}
with_claims "$(claim my-app)" ""
deploy "an update may not delete a claim" 2 "This would delete the volume claim my-app" update my-app 1.2.3 --yes
nothing_changed
says "  and says what to do first" "update my-app 1.2.3 -- --set persistence.keepOnUninstall=true"
with_claims "$(claim my-app)" "$(claim other keep)"
deploy "an update may not give a claim another name" 2 "This would delete the volume claim my-app" update my-app 1.2.3 --yes
nothing_changed
with_claims "$(claim my-app keep)" ""
deploy "a claim with keep may leave the settings" 0 "is installed" update my-app 1.2.3 --yes
with_claims "$(claim my-app)" "$(claim my-app)"
deploy "an update that has the same claim goes on" 0 "is installed" update my-app 1.2.3 --yes
with_claims "" "$(claim my-app)"
deploy "an update may not create a claim that the way back would delete" 2 "when the new version does not come up" update my-app 1.2.3 --yes
nothing_changed
with_claims "" "$(claim my-app keep)"
deploy "a new claim with keep is fine" 0 "is installed" update my-app 1.2.3 --yes
deploy "but not when helm would clean up" 2 "Leave this option out" update my-app 1.2.3 --yes -- --cleanup-on-fail
nothing_changed
with_claims "$(claim my-app)" "$(claim my-app)"
sed '/^kind: Persistent/d' "$STATE/rendered" > "$STATE/dry-run"
deploy "what helm would install counts, with the options after the hyphens" 2 "This would delete the volume claim my-app" update my-app 1.2.3 --yes
with_claims "" ""
release 5 failed > "$STATE/release"
history 5 failed 1.1 >> "$STATE/history"
cp "$STATE/objects-4" "$STATE/objects-5"
claim my-app >> "$STATE/objects-4"
deploy "after a failed update, the claims of the version that runs count" 2 "This would delete the volume claim my-app" update my-app 1.2.3 --yes
nothing_changed
with_claims "$(claim my-app)" "$(claim my-app)"
echo "Error: i/o timeout" > "$STATE/history.fail"
deploy "a cluster that does not say which versions there were" 2 "The cluster does not say which versions" update my-app 1.2.3 --yes
nothing_changed
deploy "the same for the way back" 2 "The cluster does not say which versions" back my-app --yes
nothing_changed
reset
claim my-app >> "$STATE/rendered"
deploy "the same for the first installation" 2 "when the new version does not come up" install my-app 1.2.3 -f "$work/one.yaml" --yes
nothing_changed
with_claims "$(claim my-app)" ""
{ history 3 superseded 0.9; history 4 deployed 1.0; } > "$STATE/history"
deploy "back may not delete a claim" 2 "would delete the volume claim my-app" back my-app --yes
nothing_changed
deploy "nor to a revision by its number" 2 "would delete the volume claim my-app" back my-app 3 --yes
nothing_changed

reset
release 4 deployed > "$STATE/release"
echo "Error: pod my-app-test failed" > "$STATE/test.fail"
echo "Error: ROLLBACK FAILED: dial tcp: connection refused" > "$STATE/change.fail"
echo "my-app-test|Failed| " > "$STATE/test-pod"
deploy "says when going back after the test has failed" 1 "going back failed as well" update my-app 1.2.3 --yes
says_not "  and does not say that the version before runs" "runs again"
says "  and why" "ROLLBACK FAILED"
rm "$STATE/change.fail"
echo 'my-app-test|Pending|Back-off pulling image "busybox:9" ' > "$STATE/test-pod"
deploy "a test pod that cannot start is not the fault of the Service" 1 "nobody knows whether it answers" update my-app 1.2.3 --yes
says "  names the setting" "test.image"
says "  and the reason" 'pulling image "busybox:9"'
says_not "  and nothing about the Service" "look at service and containerPort"
rm "$STATE/test-pod"
echo 'Error: pods "my-app-test" is forbidden: only images from registry.example.com' > "$STATE/test.fail"
deploy "the same for a test pod that the cluster refuses" 1 "only images from registry.example.com" update my-app 1.2.3 --yes
says_not "  and nothing about the Service" "look at service and containerPort"

# After the change has begun, 2 would say that nothing was changed.
gone="Error: Kubernetes cluster unreachable: i/o timeout"
reset
release 4 deployed > "$STATE/release"
echo "$gone" > "$STATE/cluster-gone"
echo "Error: UPGRADE FAILED: context deadline exceeded" > "$STATE/upgrade.fail"
deploy "a cluster that is gone during an update ends with 1" 1 "the cluster does not say what runs now" update my-app 1.2.3 --yes
says "  still says what helm said" "Helm says: Error: UPGRADE FAILED: context deadline exceeded"
rm "$STATE/upgrade.fail" "$STATE/release.fail"
deploy "an update that is done stays done when the cluster is gone afterwards" 0 "(revision ?)" update my-app 1.2.3 --yes
rm "$STATE/release.fail"
echo "Error: uninstallation completed with 1 error(s)" > "$STATE/change.fail"
deploy "a cluster that is gone during the removal ends with 1" 1 "The cluster does not say what is left" uninstall my-app --yes
says "  still says what helm said" "Helm says: Error: uninstallation"
rm "$STATE/release.fail" "$STATE/cluster-gone"
release 4 uninstalling > "$STATE/release"
deploy "says what is left when the removal fails" 1 'in the state "uninstalling"' uninstall my-app --yes
reset
{ history 4 superseded 1.0; history 5 deployed 1.1; } > "$STATE/history"
release 5 deployed > "$STATE/release"
echo "$gone" > "$STATE/cluster-gone"
echo "Error: ROLLBACK FAILED" > "$STATE/change.fail"
deploy "a cluster that is gone during the way back ends with 1" 1 "the cluster does not say what runs now" back my-app --yes

reset
touch "$STATE/slow"
if command -v cygpath > /dev/null; then
    echo "NOTE: Ctrl+C during an update is only tested as on Windows, because this is Windows."
else
    release 4 deployed > "$STATE/release"
    release 6 deployed > "$STATE/release-after"
    interrupt "Ctrl+C during an update ends with 1" 1 "brings the version before back" '--rollback-on-failure' update my-app 1.2.3 --yes
    called "  after helm has stopped" "helm was asked to stop"
    says "  and says what runs now" "The version before runs again: 1.2.3 (revision 6)"
    release 4 deployed > "$STATE/release"
    SIGNAL=TERM interrupt "a pipeline that is canceled gets the same" 1 "The version before runs again" '--rollback-on-failure' update my-app 1.2.3 --yes
    called "  after helm has stopped" "helm was asked to stop"
    rm "$STATE/release" "$STATE/release-after"
    interrupt "Ctrl+C during the first installation says something else" 1 "removes what it has installed" '--rollback-on-failure' \
        install my-app 1.2.3 -f "$work/one.yaml" --yes
    says "  and what is there now" "was removed again"
    interrupt_twice() { AGAIN=yes interrupt "$@"; }
    release 4 deployed > "$STATE/release"
    release 6 deployed > "$STATE/release-after"
    interrupt_twice "a second Ctrl+C does not leave helm alone" 1 "The version before runs again" '--rollback-on-failure' update my-app 1.2.3 --yes
    called "  and helm was asked to stop" "helm was asked to stop"

    # unheard <description> <signal> <file for the output> <file for the errors>    helm has to hear the signal, although nobody hears the script
    unheard() {
        local status=0 pid reader=""
        release 4 deployed > "$STATE/release"
        : > "$CALLS"
        set -m
        ./kubernetes/deploy.sh update my-app 1.2.3 --yes > "$3" 2> "$4" < /dev/null &
        pid=$!
        set +m
        if [ -p "$3" ]; then cat "$3" > /dev/null & reader=$!; fi
        for _ in {1..300}; do ! grep -q -- ' --rollback-on-failure' "$CALLS" || break; sleep 0.1; done
        sleep 0.3
        [ -z "$reader" ] || { kill "$reader"; wait "$reader"; } 2> /dev/null || true
        kill "-$2" -- "-$pid"
        wait "$pid" || status=$?
        if [ "$status" -eq 1 ]; then ok "$1"; else not_ok "$1" "exit code $status"; fi
        called "  and helm was asked to stop" "helm was asked to stop"
    }
    mkfifo "$work/pipe"
    unheard "Ctrl+C that also ends tee behind the pipe ends with 1" INT "$work/pipe" "$work/pipe"
    # It refuses every line, as a terminal does that is closed.
    unheard "a closed terminal ends with 1" HUP /dev/null /dev/full

    # Bash reads this file first. The signal comes at the worst moment: helm is about to start and has no number yet.
    cat > "$work/early.sh" << 'EOF'
set() {
    builtin set "$@"
    if [ "${1:-}" = -m ]; then kill -INT "$$"; fi
}
EOF
    release 4 deployed > "$STATE/release"
    BASH_ENV=$work/early.sh deploy "Ctrl+C just before helm starts still reaches it" 1 "The version before runs again" update my-app 1.2.3 --yes
    called "  and helm was asked to stop" "helm was asked to stop"

    rm "$STATE/release-after"
    release 4 deployed > "$STATE/release"
    interrupt "Ctrl+C before helm has changed anything ends with 2" 2 "nothing was changed" '--rollback-on-failure' update my-app 1.2.3 --yes
    printf '#!/usr/bin/env bash\necho "${@: -1}"\n' > "$work/bin/cygpath"
    chmod +x "$work/bin/cygpath"
fi
release 4 deployed > "$STATE/release"
release 5 deployed > "$STATE/release-after"
interrupt "Ctrl+C on Windows waits, because helm hears nothing there" 0 "cannot be asked to stop on Windows" '--rollback-on-failure' update my-app 1.2.3 --yes
says "  and then says what is true" "is installed in the namespace my-app"
not_called "  and helm was left alone" "helm was asked to stop"
rm -f "$work/bin/cygpath"
hash -r

# Git Bash gives a path such as /c/Users/me/values.yaml, which helm.exe and kubectl.exe do not know. Elsewhere, a small cygpath plays it.
reset
command -v cygpath > /dev/null || {
    printf '#!/usr/bin/env bash\n[ "$1" = -m ] || printf C:\necho "${@: -1}"\n' > "$work/bin/cygpath"
    chmod +x "$work/bin/cygpath"
}
sed -i.bak 's/^echo "helm \$\*" >> "\$CALLS"$/echo "helm $* KUBECONFIG=$KUBECONFIG" >> "$CALLS"/' "$work/bin/helm"
file=$work/one.yaml
KUBECONFIG=$work/config deploy "on Windows, every path is one that Windows knows" 0 "is installed" \
    install my-app 1.2.3 -f "$file" --yes -- -f "$file,https://example.com/a.yaml" --values="$file" --set-file "a=$file,b=$file" --set-file=c="$file" --set d="$file"
path='[A-Z]:/[^ ,]*/one.yaml'
called "  of -f, --values and --set-file" " upgrade .* -f $path -f $path,https://example.com/a.yaml --values $path --set-file a=$path,b=$path --set-file c=$path --set d=/[^ ]* "
called "  and of KUBECONFIG" " KUBECONFIG=[A-Z]:/[^ ]*/config$"
mv "$work/bin/helm.bak" "$work/bin/helm"
rm -f "$work/bin/cygpath"
hash -r
reset
touch "$STATE/slow"
{ history 4 superseded 1.0; history 5 deployed 1.1; } > "$STATE/history"
release 5 deployed > "$STATE/release"
interrupt "Ctrl+C on the way back waits until it is done" 0 "going back cannot stop halfway" ' rollback ' back my-app --yes
called "  and helm was left alone" "it was finished"
SIGNAL=TERM interrupt "a pipeline that is canceled does not break the way back" 0 "runs 1.2.3 again" ' rollback ' back my-app --yes
called "  and helm was left alone" "it was finished"
interrupt "Ctrl+C during the removal waits until it is done" 0 "removing cannot stop halfway" ' uninstall ' uninstall my-app --yes
called "  and helm was left alone" "it was finished"

reset
release 4 deployed > "$STATE/release"
deploy "help does not hide behind a command" 2 "is not a version" update my-app help --yes
nothing_changed
for option in -h --help; do
    deploy "$option next to a command does not say that it is done" 2 "$option stands alone" update my-app 1.2.3 --yes "$option"
    nothing_changed
    deploy "$option alone shows the commands" 0 "back NAME [REVISION]" "$option"
done
deploy "takes options with an equals sign" 0 "is installed in the namespace other of kind-a" \
    install my-app 1.2.3 --namespace=other --context=kind-a --values="$work/one.yaml" --timeout=90s
called "  as if they were written with a space" "^helm --kube-context kind-a -n other upgrade .*/one.yaml .* --timeout 90s "
for option in -n --namespace --context --timeout --values; do
    deploy "refuses an empty $option" 2 "$option is empty" update my-app 1.2.3 --yes "$option" ""
    nothing_changed
done
deploy "refuses an empty option with an equals sign" 2 "--context is empty" update my-app 1.2.3 --yes --context=
for command in check update back; do
    deploy "refuses an empty version for $command" 2 "The version is empty" "$command" my-app "" --yes
    nothing_changed
done
for option in "-n other" -nother "--namespace other" --namespace=other "--kube-context b" --kube-context=b "--kubeconfig f" --kubeconfig=f \
    "--kube-token t" --kube-apiserver=https://b "--kube-as-user root"; do
    # shellcheck disable=SC2086 # two words
    deploy "refuses $option for helm alone" 2 "$([[ "$option" == -n* || "$option" == --namesp* ]] && echo "--namespace NAME" || echo "not for kubectl")" \
        update my-app 1.2.3 --yes -- $option
    nothing_changed
done
for option in --dry-run --dry-run=client; do
    deploy "refuses $option, after which it would say that it is done" 2 "To see whether everything fits: ./kubernetes/deploy.sh check my-app" \
        update my-app 1.2.3 --yes -- "$option"
    nothing_changed
done
deploy "refuses --help after the hyphens" 2 "helm would change nothing" update my-app 1.2.3 --yes -- --help
nothing_changed
deploy "a value may look like such an option" 0 "is installed" update my-app 1.2.3 --yes -- --set-string --kube-context=b
sed -i.bak 's/^echo "helm \$\*" >> "\$CALLS"$/echo "helm $*" >> "$CALLS"; env | grep -E "^HELM_(KUBE|NAMESPACE)" >> "$CALLS"/' "$work/bin/helm"
export HELM_KUBECONTEXT=b HELM_KUBETOKEN=t HELM_NAMESPACE=other
deploy "says that variables of helm do not count" 0 "The variable HELM_KUBECONTEXT does not count" update my-app 1.2.3 --yes
not_called "  and helm does not see them" "^HELM_"
unset HELM_KUBECONTEXT HELM_KUBETOKEN HELM_NAMESPACE

reset
deploy "update refuses what is not installed" 2 "Install it: ./kubernetes/deploy.sh install my-app 1.2.3" update my-app 1.2.3 -f "$work/one.yaml" --yes
nothing_changed
release 4 deployed > "$STATE/release"
deploy "install also updates" 0 "is installed" install my-app 1.2.3 -f "$work/one.yaml" --yes
echo "Error: Get \"https://a\": getting credentials: exec: executable kubelogin not found" > "$STATE/release.fail"
deploy "a program for the sign-in that is missing does not look like a new application" 2 "does not say whether my-app is installed" \
    install my-app 1.2.3 -f "$work/one.yaml" --yes
nothing_changed
rm "$STATE/release.fail"
echo "Error: i/o timeout" > "$STATE/values.fail"
deploy "refuses to guess the settings" 2 "does not say with which settings" update my-app 1.2.3 --yes
nothing_changed
rm "$STATE/values.fail"
echo "WARNING: version difference between client (1.36) and server (1.38)" > "$STATE/objects.fail"
echo 'Error: Service "my-app" exists and cannot be imported: invalid ownership metadata' > "$STATE/dry-run.fail"
deploy "a warning of kubectl does not hide what helm refuses" 2 "invalid ownership metadata" update my-app 1.2.3 --yes
nothing_changed
reset
missing secrets > "$STATE/secret-my-registry.fail"
deploy "the login for the registry stays out of the history of the shell" 2 "read -rs TOKEN" install my-app 1.2.3 -f "$work/one.yaml" --yes
says "  and out of the advice" '--docker-password="$TOKEN"'

# The output is cut off in the middle, as with "| less" and q
reset
release 4 deployed > "$STATE/release"
echo "Error: pod my-app-test failed" > "$STATE/test.fail"
echo "my-app-test|Failed| " > "$STATE/test-pod"
touch "$STATE/slow"
: > "$CALLS"
set +o pipefail
./kubernetes/deploy.sh update my-app 1.2.3 --yes 2>&1 < /dev/null | sed '/^Installing/q' > /dev/null
status=${PIPESTATUS[0]}
set -o pipefail
if [ "$status" -eq 1 ]; then ok "a reader that has gone ends with 1"; else not_ok "a reader that has gone ends with 1" "exit code $status"; fi
called "  and helm goes back to the version before" ' rollback my-app 4 --wait'
reset
release 4 deployed > "$STATE/release"
deploy "options for helm that would not count are refused" 2 "count only for check, install and update, not for back" back my-app --yes -- --force
nothing_changed

reset
release 4 deployed > "$STATE/release"
deploy "status says that it works" 0 "All copies work." status my-app
echo "2 1" > "$STATE/copies"
deploy "status says that a copy is missing" 1 "Not all copies work" status my-app
echo "Error from server: i/o timeout" > "$STATE/copies.fail"
deploy "status does not guess when the cluster does not answer" 2 "does not say whether my-app works" status my-app
rm "$STATE/copies.fail"
echo > "$STATE/copies"
echo cronjob.batch/my-app > "$STATE/cronjob"
deploy "status knows a job" 0 "It is a job" status my-app
reset
deploy "status of something that is not installed ends with 2" 2 "There is no my-app" status my-app

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
