#!/usr/bin/env bash
# Installs and updates an application in Kubernetes with the chart in helm/service: checks everything first, waits until the
# new version works, and brings the old one back when it does not.
#
#   ./kubernetes/deploy.sh COMMAND NAME [VERSION] [options] [-- options for helm, with check, install and update]
#
#   check NAME [VERSION]       run every check, change nothing
#   install NAME VERSION       install it, the first time with -f values.yaml. When it is installed already, the same as update
#   update NAME VERSION        another version of what is installed, or changed values with -f
#   status NAME                does it run, and which version
#   logs NAME [--follow]       the last lines of all its pods
#   history NAME               what was installed when, by whom, and how it ended
#   back NAME [REVISION]       the version before, or the one with this number in the history
#   uninstall NAME             remove it. Its volumes stay
#
#   -n, --namespace NAME       not given: the name of the application
#   -f, --values FILE          the settings, as often as you like, the last one wins. Not given: those it was installed with
#   --context NAME             the cluster, from "kubectl config get-contexts". Not given: the one kubectl uses now
#   --timeout 5m               how long the new version may take to get ready
#   --yes                      do not ask before a change. A pipeline needs this or --context
#
# A volume claim is never deleted, not even when a change fails. What would do so is refused. Ctrl+C stops an installation or
# update, and the old version comes back. Going back and removing are finished first, because helm cannot stop them halfway, and
# on Windows an update as well.
#
# It runs on your computer or in a pipeline, not in the cluster, and needs kubectl, helm 3 or 4, and Bash.
#
# Exit codes of install, update, back and uninstall: 0 = done, 1 = it failed after the change had begun, and the last lines say
# what runs now: after an update, the old version. 2 = nothing was changed. status: 1 = it does not run. check: 2 = something
# has to be fixed.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: leave arguments such as /data alone

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
if command -v cygpath > /dev/null; then ROOT=$(cygpath -m "$ROOT"); fi
CHART=$ROOT/helm/service
# The oldest version of Kubernetes, 1.x, that still gets security fixes: https://kubernetes.io/releases/ (1.34 ended in
# October 2026). The chart itself says how old a cluster may be at most.
OLDEST_WITH_FIXES=35

# "yes" from the moment on when helm may have changed something. Then 2, "nothing was changed", would be a lie.
CHANGING=no

fail() {
    echo "ERROR: $1" >&2
    shift
    local line
    for line in "$@"; do [ -z "$line" ] || printf '  %s\n' "$line" >&2; done
    [ "$CHANGING" == no ] || exit 1
    exit 2
}

# kubectl writes both: the first for what the cluster says, the second for what it says itself.
WARNING='^(Warning|WARNING):'

FIXES=0
ok() { echo "  ok   $1"; }
advice() {
    local line
    for line in "$@"; do [ -z "$line" ] || printf '       %s\n' "$line"; done
}
fix() { FIXES=$((FIXES + 1)); echo "  FIX  $1"; shift; advice "$@"; }
look() { echo "  LOOK $1"; shift; advice "$@"; }

# Git Bash on Windows: helm and kubectl do not know a path such as /c/Users/me, which is also what ~ becomes.
native() { # <path>
    if [[ "$1" == /* ]] && command -v cygpath > /dev/null; then cygpath -am "$1"; else printf '%s\n' "$1"; fi
}

# The same for the value of --values, a list of files, and of --set-file, a list such as key=file
native_list() { # <list>
    local part parts result=""
    IFS=, read -ra parts <<< "$1"
    for part in "${parts[@]}"; do
        case "$part" in
            /*) part=$(native "$part") ;;
            *=/*) part=${part%%=*}=$(native "${part#*=}") ;;
        esac
        result+=${result:+,}$part
    done
    printf '%s\n' "$result"
}

k() { kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"; }
h() { helm --kube-context "$CONTEXT" -n "$NAMESPACE" "$@"; }

# ---------------------------------------------------------------------------------------------------------------------
# What is there
# ---------------------------------------------------------------------------------------------------------------------

# Sets REVISION, STATUS and VERSION_NOW of the installed release, or leaves them empty. 1 = the cluster does not say, and
# ANSWER is what it said instead.
read_release() {
    REVISION="" STATUS="" VERSION_NOW=""
    if ! ANSWER=$(h history "$NAME" --max 1 -o yaml 2>&1); then
        # Not only "not found": that also stands in the error about a program for the sign-in that is missing.
        [[ "$ANSWER" == *"release: not found"* ]] || return 1
        return 0
    fi
    REVISION=$(field revision <<< "$ANSWER")
    STATUS=$(field status <<< "$ANSWER")
    VERSION_NOW=$(version_of "$REVISION")
}

find_release() {
    local chart
    read_release || fail "The cluster does not say whether $NAME is installed." "$(tail -n 1 <<< "$ANSWER")"
    [ -n "$REVISION" ] || return 0
    chart=$(field chart <<< "$ANSWER")
    # Somebody else's application with the same name is not ours to change.
    [[ "$chart" =~ ^service-[0-9] ]] || fail "$NAME in the namespace $NAMESPACE was installed from another chart: $chart." \
        "Take another name, or look after it with helm."
}

field() { sed -nE "s/^[- ] *$1: *//p" | tail -n 1 | tr -d "\"'\r"; }

# The tag of the image in a revision
version_of() { # <revision>
    h get manifest "$NAME" --revision "$1" 2> /dev/null | sed -nE 's/^ +(- )?image: *"?([^"]*)"?.*$/\2/p' | head -n 1 | sed -E 's/@.*$//; s/^.*://' || true
}

# All revisions, one in each line: number, status, and the number it was copied from by going back, or a hyphen
list_revisions() {
    h history "$NAME" -o yaml 2> /dev/null | tr -d "\r\"'" | awk '
        function flush() { if (number != "") print number, status, copy; number = status = ""; copy = "-" }
        /^- / { flush() }
        { sub(/^[- ] */, "") }
        /^revision: / { number = $2 }
        /^status: / { status = $2 }
        /^description: Rollback to / { copy = $4 }
        END { flush() }' | sort -n
}

# The revision that worked last: what helm goes back to when an update fails.
working_revision() { list_revisions | awk '$2 == "deployed" { number = $1 } END { print number }'; }

# The command that helps when an update or the first installation was killed.
way_out() {
    if [ "$STATUS" == pending-install ] || [ "${REVISION:-0}" == 1 ]; then
        echo "$0 uninstall $NAME$SUFFIX, which keeps the volumes, and then install it again"
    else
        echo "$0 back $NAME$SUFFIX"
    fi
}

need_release() {
    find_release
    [ -n "$REVISION" ] || fail "There is no $NAME in the namespace $NAMESPACE of $CONTEXT." \
        "What is there: helm list --all-namespaces --kube-context $CONTEXT" "Install it: $0 install $NAME 1.2.3 -f values.yaml"
}

# "server Kubernetes version" and "own kubectl version", as the number after 1.
minor_of() { sed -E 's/^v?1\.([0-9]+).*$/\1/' <<< "$1"; }

check_cluster() {
    local answer client server oldest
    if ! answer=$(k version -o yaml 2>&1); then
        fail "The cluster $CONTEXT does not answer." "$(grep -vE "$WARNING" <<< "$answer" | tail -n 1)" \
            "Is it running? Do you need the VPN, or to sign in again? Try: kubectl --context $CONTEXT get pods -n $NAMESPACE"
    fi
    client=$(sed -n '/^clientVersion:/,/^[a-z]*Version:/s/^ *gitVersion: //p' <<< "$answer" | head -n 1 | tr -d '\r"')
    server=$(sed -n '/^serverVersion:/,$s/^ *gitVersion: //p' <<< "$answer" | head -n 1 | tr -d '\r"')
    [ -n "$server" ] || fail "The cluster $CONTEXT does not say which version it has." "Try: kubectl --context $CONTEXT version"
    SERVER_VERSION=$server
    oldest=$(sed -nE 's/^kubeVersion: ">=1\.([0-9]+).*$/\1/p' "$CHART/Chart.yaml")
    if [ "$(minor_of "$server")" -lt "$oldest" ]; then
        fix "The cluster has Kubernetes $server. The chart needs 1.$oldest or later" "Update the cluster: https://kubernetes.io/releases/"
    elif [ "$(minor_of "$server")" -lt "$OLDEST_WITH_FIXES" ]; then
        look "The cluster has Kubernetes $server, which gets no security fixes any more" "Update it: https://kubernetes.io/releases/"
    else
        ok "The cluster answers, with Kubernetes $server"
    fi
    if [ "$(($(minor_of "$server") - $(minor_of "$client")))" -gt 1 ]; then
        look "Your kubectl is $client, more than one version older than the cluster" "Update it: https://kubernetes.io/docs/tasks/tools/"
    fi
}

check_namespace() {
    local answer create="kubectl --context $CONTEXT apply -k $ROOT/kubernetes/namespace"
    [ "$NAMESPACE" == my-app ] || create="kubectl kustomize $ROOT/kubernetes/namespace | sed 's/my-app/$NAMESPACE/' | kubectl --context $CONTEXT apply -f -"
    if answer=$(k get namespace "$NAMESPACE" -o 'jsonpath={.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>&1); then
        POD_SECURITY=$answer
        ok "The namespace $NAMESPACE exists${answer:+, with the Pod Security Standard \"$answer\"}"
    elif [[ "$answer" == *NotFound* ]]; then
        fix "There is no namespace $NAMESPACE" "Is the name right? An administrator creates it with its rights, limits and network rules:" "  $create"
        return 1
    elif [[ "$answer" == *orbidden* ]]; then
        # The account of the pipeline (kubernetes/namespace/deployer.yaml) may only look into the namespace.
        ok "The namespace $NAMESPACE is not visible to this account, which is normal for a pipeline"
    else
        fail "The cluster $CONTEXT refuses to answer." "$(tail -n 1 <<< "$answer")" "Sign in again, or see: kubectl --context $CONTEXT auth whoami"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# What would be installed
# ---------------------------------------------------------------------------------------------------------------------

# Fills VALUES, the options with the settings.
collect_values() {
    local file
    VALUES=()
    if [ "${#FILES[@]}" -gt 0 ]; then
        for file in "${FILES[@]}"; do VALUES+=(-f "$file"); done
    elif [ -n "$REVISION" ]; then
        # Otherwise, helm would go back to the defaults of the chart for everything but the version.
        h get values "$NAME" -o yaml > "$WORK/values.yaml" 2> "$WORK/answer" ||
            fail "The cluster does not say with which settings $NAME was installed." "$(tail -n 1 "$WORK/answer")"
        VALUES+=(-f "$WORK/values.yaml")
        ok "The settings are those of the installed version, because there is no -f"
    elif [ "${#EXTRA_VALUES[@]}" -eq 0 ]; then
        fail "$NAME is not installed yet, so this needs its settings: -f values.yaml" "Start from one of these: $ROOT/helm/examples"
    fi
    VALUES+=("${EXTRA_VALUES[@]}")
    # Last, so that it wins over image.tag in a file.
    [ -z "$VERSION" ] || VALUES+=(--set-string "image.tag=$VERSION")
}

check_values() {
    local answer images
    if ! answer=$(h template "$NAME" "$CHART" --kube-version "$SERVER_VERSION" --skip-tests "${VALUES[@]}" 2>&1 > "$WORK/rendered.yaml") ||
        ! answer=$(h lint "$CHART" --strict "${VALUES[@]}" 2>&1); then
        fix "The settings do not fit to the chart" "$(grep -vE '^(==>|$)|WARNING: |icon is recommended|Use --debug' <<< "$answer" | sed '2,$s/^/       /' | head -n 12)" \
            "Every setting is explained in $CHART/values.yaml"
        return 1
    fi
    images=$(sed -nE 's/^ +(- )?image: *"?([^"]*)"?.*$/\2/p' "$WORK/rendered.yaml" | sort -u | paste -sd ' ' -)
    if [ -n "$VERSION" ] && [[ "$images" == *@* ]] && [[ "${EXTRA[*]}" != *image.digest* ]]; then
        fix "The values set image.digest, which wins over the version: $VERSION would not be installed" \
            "Remove image.digest from the file, or give the new one with it: -- --set image.digest=sha256:..."
        return 1
    fi
    ok "The settings fit to the chart. It will run $images"
}

# Prints what the objects refer to: "<kind> <name> <key> <optional> <namespace>", and "made <kind> <name>" for each object. It
# reads the output of this chart, where each value has a line of its own.
references() {
    awk '
        function flush() {
            if (ref != "" && name != "") print ref, name, (key == "" ? "-" : key), (optional == "" ? "false" : optional), (space == "" ? "-" : space)
            name = key = optional = space = ""
        }
        function value(text) { sub(/^[^:]*: */, "", text); gsub(/["\r]/, "", text); return text }
        /^ *#/ || /^ *$/ { next }
        /^---/ { flush(); ref = kind = ""; next }
        /^kind: / { kind = value($0) }
        /^  name: / && !(NR in seen) { if (kind != "") print "made", kind, value($0); seen[NR] }
        {
            text = $0; match(text, /^ */); depth = RLENGTH; text = substr(text, depth + 1)
            item = 0
            while (substr(text, 1, 2) == "- ") { item = 1; start = depth; depth += 2; text = substr(text, 3) }
            if (ref != "") {
                if (item && list && start >= from) flush()
                else if (depth <= from) { flush(); ref = "" }
            }
            if (ref != "") {
                if (text ~ /^(name|secretName): /) name = value(text)
                else if (text ~ /^key: /) key = value(text)
                else if (text ~ /^optional: /) optional = value(text)
                else if (text ~ /^namespace: /) space = value(text)
                next
            }
            if (text ~ /^(secretRef|secretKeyRef|secret):/) { ref = "secret"; list = 0; from = depth }
            else if (text ~ /^(configMapRef|configMapKeyRef|configMap):/) { ref = "configmap"; list = 0; from = depth }
            else if (text ~ /^imagePullSecrets:/) { ref = "pull"; list = 1; from = depth }
            else if (text ~ /^parentRefs:/) { ref = "gateway"; list = 1; from = depth }
            else if (text ~ /^claimName: /) print "claim", value(text), "- false -"
            else if (text ~ /^ingressClassName: /) print "class", value(text), "- false -"
            else if (kind == "Ingress" && text ~ /^secretName: /) print "certificate", value(text), "- false -"
        }
        END { flush() }' "$WORK/rendered.yaml" | sort -u
}

# look_up <description> <kubectl get arguments>...    0 = it is there, 1 = it is not, 2 = this account may not see it
look_up() {
    local what=$1 answer
    shift
    if answer=$(k get "$@" 2>&1); then
        FOUND=$answer
        return 0
    fi
    case "$answer" in
        *NotFound* | *"doesn't have a resource type"*) return 1 ;;
        *orbidden*) look "This account may not see whether $what exists" "Ask somebody who may: kubectl get ${*} -n $NAMESPACE"; return 2 ;;
        *) fail "The cluster does not say whether $what exists." "$(tail -n 1 <<< "$answer")" ;;
    esac
}

check_references() {
    local kind name key optional space found=() code
    references > "$WORK/references"
    while read -r kind name key optional space <&3; do
        code=0
        [ "$optional" != true ] || continue
        case "$kind" in
            secret)
                # The names of the keys, never a value
                look_up "the Secret $name" secret "$name" -o 'go-template={{range $key, $value := .data}}{{$key}}{{"\n"}}{{end}}' || code=$?
                if [ "$code" -eq 1 ]; then
                    fix "There is no Secret $name, and the pods would not start without it" "Write its variables into a file that is not in Git, one NAME=value in each line:" \
                        "  kubectl --context $CONTEXT create secret generic $name -n $NAMESPACE --from-env-file=$name.env"
                elif [ "$code" -eq 0 ] && [ "$key" != - ] && ! grep -Fqx -- "$key" <<< "$FOUND"; then
                    fix "The Secret $name has no key $key, which env in the values names" "It has: $(paste -sd ' ' - <<< "$FOUND")"
                elif [ "$code" -eq 0 ]; then
                    found+=("Secret $name")
                fi ;;
            pull)
                look_up "the Secret $name" secret "$name" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("Secret $name")
                [ "$code" -ne 1 ] || fix "There is no Secret $name with the login for the registry (imagePullSecrets)" "Create it, with a token that may only read. The first line keeps it out of the history of your shell:" \
                    "  read -rs TOKEN" \
                    "  kubectl --context $CONTEXT create secret docker-registry $name -n $NAMESPACE --docker-server=ghcr.io --docker-username=USER --docker-password=\"\$TOKEN\"" ;;
            configmap)
                ! grep -Fqx "made ConfigMap $name" "$WORK/references" || continue
                look_up "the ConfigMap $name" configmap "$name" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("ConfigMap $name")
                [ "$code" -ne 1 ] || fix "There is no ConfigMap $name, and the pods would not start without it" \
                    "  kubectl --context $CONTEXT create configmap $name -n $NAMESPACE --from-env-file=$name.env" ;;
            claim)
                ! grep -Fqx "made PersistentVolumeClaim $name" "$WORK/references" || continue
                look_up "the volume claim $name" pvc "$name" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("volume claim $name")
                [ "$code" -ne 1 ] || fix "There is no volume claim $name (persistence.existingClaim)" "Leave the setting empty, and the chart creates one" ;;
            gateway)
                [ "$space" != - ] || space=$NAMESPACE
                look_up "the Gateway $name" gateways.gateway.networking.k8s.io "$name" -n "$space" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("Gateway $name")
                [ "$code" -ne 1 ] || fix "There is no Gateway $name in the namespace $space (httpRoute.parentRefs)" \
                    "What is there: kubectl --context $CONTEXT get gateway --all-namespaces" "How to get one: $ROOT/docs/production/kubernetes.md, step 4" ;;
            class)
                look_up "the ingress class $name" ingressclass "$name" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("ingress class $name")
                [ "$code" -ne 1 ] || fix "There is no ingress class $name (ingress.className)" "What is there: kubectl --context $CONTEXT get ingressclass" ;;
            certificate)
                look_up "the certificate $name" secret "$name" -o name || code=$?
                [ "$code" -ne 0 ] || found+=("certificate $name")
                [ "$code" -ne 1 ] || look "There is no certificate $name yet (ingress.tlsSecretName)" "Right when cert-manager is to get it. Otherwise:" \
                    "  kubectl --context $CONTEXT create secret tls $name -n $NAMESPACE --cert=app.crt --key=app.key" ;;
        esac
    done 3< <(grep -v '^made ' "$WORK/references" || true)
    [ "${#found[@]}" -eq 0 ] || ok "What the pods need is there: $(printf '%s\n' "${found[@]}" | sort -u | paste -sd , - | sed 's/,/, /g')"
}

# What a refusal means, in the words of somebody who has to repair it.
hint() { # <message>
    case "$1" in
        *"no matches for kind \"HTTPRoute\""*) echo "The cluster has no Gateway API. How to get it: $ROOT/docs/production/kubernetes.md, step 4" ;;
        *"exceeded quota"*) echo "The namespace may not use more. See: kubectl --context $CONTEXT describe resourcequota -n $NAMESPACE" ;;
        *"cannot "*" resource "*) echo "This account lacks the right. An administrator gives it: $ROOT/kubernetes/namespace/deployer.yaml" ;;
        *"immutable"* | *"Forbidden: may not"*)
            echo "Kubernetes cannot change this in an existing object. Leave the setting as it was, or create it anew under another name" ;;
        *"invalid ownership metadata"* | *AlreadyExists* | *"already exists"*)
            echo "An object with this name is there and does not belong to $NAME. Take another name, or remove it if nobody needs it" ;;
        *"another operation"*)
            echo "Another update is running, or one was killed. When none is running: $(way_out)" ;;
        *"admission webhook"* | *"ValidatingAdmissionPolicy"*) echo "A rule of this cluster refuses it. The people who run the cluster know why" ;;
    esac
}

# Sends the objects to the cluster, which checks them with all its rules and saves nothing.
check_objects() {
    local answer line file dry=(--dry-run=server) missing=() text=""
    mkdir "$WORK/objects" "$WORK/claims"
    awk -v dir="$WORK" '
        /^---/ { file = ""; text = ""; next }
        { text = text $0 "\n" }
        /^kind: / { count++; file = dir "/" ($2 ~ /^PersistentVolumeClaim/ ? "claims" : "objects") "/" sprintf("%03d", count) ".yaml"; printf "%s", text > file; text = ""; next }
        file != "" { printf "%s\n", $0 > file }' "$WORK/rendered.yaml"
    # "replace" for what is there and "create" for the rest. "apply" would mix a changed list, such as the ports, with the old one.
    k replace "${dry[@]}" -f "$WORK/objects" > /dev/null 2> "$WORK/answer" || true
    for file in "$WORK"/objects/*.yaml; do
        [[ "$(grep -F "${file##*/}" "$WORK/answer")" != *'(NotFound)'* ]] || missing+=(-f "$file")
    done
    grep -v '(NotFound)' "$WORK/answer" > "$WORK/refused" || true
    [ "${#missing[@]}" -eq 0 ] || k create "${dry[@]}" "${missing[@]}" > /dev/null 2>> "$WORK/refused" || true
    [ -z "$(ls "$WORK/claims")" ] || k apply "${dry[@]}" -f "$WORK/claims" > /dev/null 2>> "$WORK/refused" || true
    # Helm looks at more: whether the objects belong to this release, and whether another update is running.
    h upgrade --install "$NAME" "$CHART" "$DRY_RUN" "${VALUES[@]}" "${EXTRA_OTHER[@]}" > "$WORK/dry-run" 2> "$WORK/helm" || true
    # It says the same about an object that the cluster has refused already.
    grep -vqE "$WARNING|^$" "$WORK/refused" || grep -i '^Error' "$WORK/helm" >> "$WORK/refused" || true

    if grep -q 'would violate PodSecurity' "$WORK/refused"; then
        text=$(grep -m 1 'would violate PodSecurity' "$WORK/refused" | sed -E 's/^Warning: //')
        if [ -n "$POD_SECURITY" ] && [[ "$text" == *"\"$POD_SECURITY:"* ]]; then
            fix "The namespace refuses the pods, which want more rights than it allows" "$text" "Remove what loosens podSecurityContext or containerSecurityContext in the values"
        else
            look "The pods want more rights than the namespace recommends" "$text" "When it also enforces this, no pod starts"
        fi
    fi
    # One line for each refusal. Kubernetes writes the single points below, with a star, and sometimes a comparison of the objects.
    answer=$(grep -vE "$WARNING"'|ensure CRDs|^$|^[-+@{}[:space:]]' "$WORK/refused" | tr -d '\r' |
        awk '/^\* / { line = line " " $0; next } { if (line != "") print line; line = $0 } END { if (line != "") print line }' | sed -E "s/error when [a-z]+ \"[^\"]*\": //; s/ from \"[^\"]*\"//" | sort -u) || true
    if [ -z "$answer" ]; then
        [ -n "$text" ] || ok "The cluster accepts all objects. It has checked them and saved nothing"
        return
    fi
    while read -r line; do
        fix "The cluster refuses this: $line" "$(hint "$line")"
    done <<< "$answer"
}

# The names of the volume claims in the first file that are not in the second. helm deletes those when it goes from the first to
# the second, unless they are marked with "keep". With "all", the marked ones as well.
lost_claims() { # <objects> <objects> [all]
    awk -v all="${3:-}" '
        function flush() {
            if (claim && name != "") {
                if (file == 2) stays[name]
                else if (!keep || all != "") goes[name]
            }
            claim = keep = 0; name = ""
        }
        { sub(/\r$/, "") }
        FNR == 1 { flush(); file++ }
        /^---/ { flush() }
        /^kind: *"?PersistentVolumeClaim"?$/ { claim = 1 }
        /^  name: / && name == "" { name = $2; gsub(/"/, "", name) }
        /^ +"?helm\.sh\/resource-policy"?: *"?keep"?$/ { keep = 1 }
        END { flush(); for (name in goes) if (!(name in stays)) print name }' "$1" "$2" | sort | paste -sd ' ' -
}

# Writes the objects of a revision into a file. Without them, nobody knows what a change would delete.
objects_of() { # <revision> <file>
    if ! h get manifest "$NAME" --revision "$1" > "$2" 2> "$WORK/answer" || ! grep -q '^kind:' "$2"; then
        fail "The cluster does not say what belongs to revision $1 of $NAME, so nobody knows whether this would delete data." \
            "$(tail -n 1 "$WORK/answer")"
    fi
    # The next file is read after this one. It has to begin with a line of its own.
    echo "---" >> "$2"
}

# Neither the update nor the way back after a failure may delete a volume claim.
check_claims() {
    local working="" lost born
    # What helm would really install, with the options after the two hyphens
    sed -n '/^MANIFEST:/,/^NOTES:/p' "$WORK/dry-run" | sed '1d; /^NOTES:/d' > "$WORK/next"
    grep -q '^kind:' "$WORK/next" || cp "$WORK/rendered.yaml" "$WORK/next"
    printf -- '---\n' > "$WORK/now"
    printf -- '---\n' > "$WORK/working"
    if [ -n "$REVISION" ]; then
        objects_of "$REVISION" "$WORK/now"
        cp "$WORK/now" "$WORK/working"
        working=$(working_revision) || fail "The cluster does not say which versions of $NAME there were, so nobody knows whether this would delete data." \
            "Try again, or see: $0 history $NAME$SUFFIX"
        if [ -n "$working" ] && [ "$working" != "$REVISION" ]; then
            # The last update failed. helm compares with the version before it.
            objects_of "$working" "$WORK/working"
            cat "$WORK/working" >> "$WORK/now"
        fi
    fi
    lost=$(lost_claims "$WORK/now" "$WORK/next")
    [ -z "$lost" ] || fix "This would delete the volume claim $lost, with its data" \
        "It is not in the new settings, or has another name there. First mark it, so that it stays:" \
        "  $0 update $NAME ${VERSION_NOW:-VERSION}$SUFFIX -- --set persistence.keepOnUninstall=true"
    born=$(lost_claims "$WORK/next" "$WORK/working")
    [ -z "$born" ] || fix "This creates the volume claim $born, and would delete it with its data when the new version does not come up" \
        "Set persistence.keepOnUninstall: true in the values. When nobody needs the data any more:" \
        "  kubectl --context $CONTEXT delete pvc $born -n $NAMESPACE"
    if [ -z "$born" ] && [[ " ${EXTRA_OTHER[*]} " == *" --cleanup-on-fail"* ]]; then
        born=$(lost_claims "$WORK/next" "$WORK/working" all)
        [ -z "$born" ] || fix "With --cleanup-on-fail, helm deletes the new volume claim $born when the new version does not come up" "Leave this option out"
    fi
}

run_checks() {
    check_cluster
    check_namespace || return 0
    find_release
    [ -n "$REVISION" ] || [ "$COMMAND" != update ] ||
        fail "There is no $NAME in the namespace $NAMESPACE of $CONTEXT, so there is nothing to update." \
            "Install it: $0 install $NAME $VERSION -f values.yaml$SUFFIX" "What is there: helm list --all-namespaces --kube-context $CONTEXT"
    if [ -n "$REVISION" ]; then
        ok "Installed now: ${VERSION_NOW:-?} (revision $REVISION, $STATUS)"
    else
        ok "$NAME is not installed yet"
    fi
    collect_values
    check_values || return 0
    check_references
    check_objects
    check_claims
}

# ---------------------------------------------------------------------------------------------------------------------
# Changes
# ---------------------------------------------------------------------------------------------------------------------

# A pipeline cannot answer, so it has to name the cluster or say --yes. Before the checks, which take a while.
can_confirm() {
    [ "$YES" == yes ] || [ -n "$CONTEXT_OPTION" ] || [ -t 0 ] ||
        fail "Nobody is here to say yes to a change in the cluster $CONTEXT." "Name the cluster with --context $CONTEXT, or add --yes"
}

confirm() { # <question>
    local answer=""
    [ "$YES" != yes ] || return 0
    [ -t 0 ] || return 0
    echo
    read -r -p "$1 [y/N] " answer || true
    [[ "$answer" =~ ^[yY]([eE][sS])?$ ]] || fail "Nothing was changed."
}

who() { echo "${GITHUB_ACTOR:-${GITLAB_USER_LOGIN:-${BUILD_REQUESTEDFOR:-${USER:-${USERNAME:-unknown}}}}}"; }

# The pods, without that of "helm test", one in each line: name, removed at, ready, restarts, why it waits, message, how it
# ended before, exit code, why it has no node
list_pods() {
    k get pods -l "app.kubernetes.io/instance=$NAME" -o 'jsonpath={range .items[*]}{.metadata.name}{"|"}{.metadata.deletionTimestamp}{"|"}{.status.containerStatuses[0].ready}{"|"}{.status.containerStatuses[0].restartCount}{"|"}{.status.containerStatuses[0].state.waiting.reason}{"|"}{.status.containerStatuses[0].state.waiting.message}{"|"}{.status.containerStatuses[0].lastState.terminated.reason}{"|"}{.status.containerStatuses[0].lastState.terminated.exitCode}{"|"}{.status.conditions[?(@.type=="PodScheduled")].message}{"\n"}{end}' 2> /dev/null | grep -vE '^[^|]*-test[|]'
}

list_events() { k get events --field-selector type=Warning --sort-by=.lastTimestamp --no-headers -o 'custom-columns=T:.lastTimestamp,N:.count,O:.involvedObject.name,R:.reason,M:.message' 2> /dev/null || true; }

# When helm gives up, it removes the new pods, and with them the reason. So somebody has to look while it waits.
watch_pods() {
    local pod removed ready restarts waits rest lines
    while :; do
        while IFS='|' read -r pod removed ready restarts waits rest; do
            if [ -z "$pod" ] || [ -n "$removed" ] || [ "$ready" == true ] || grep -Fqx -- "$pod" "$WORK/old-pods"; then continue; fi
            echo "$pod|$restarts|$waits|$rest" >> "$WORK/pod"
            lines=""
            [ "${restarts:-0}" == 0 ] || lines=$(k logs "$pod" --previous --tail 15 2> /dev/null) || true
            [ -n "$lines" ] || lines=$(k logs "$pod" --tail 15 2> /dev/null) || true
            [ -z "$lines" ] || [[ "$lines" == "unable to retrieve"* ]] || printf '%s\n' "$lines" > "$WORK/log"
            break
        done < <(list_pods)
        sleep 2
    done
}

start_watching() {
    list_pods | cut -d '|' -f 1 > "$WORK/old-pods" || true
    list_events > "$WORK/old-events"
    rm -f "$WORK/pod" "$WORK/log"
    watch_pods &
    WATCHER=$!
}

stop_watching() {
    [ -n "${WATCHER:-}" ] || return 0
    kill "$WATCHER" 2> /dev/null || true
    wait "$WATCHER" 2> /dev/null || true
    WATCHER=""
}

# Why the new pods did not get ready, as far as somebody could see it.
explain() {
    local pod="" restarts="" waits="" message="" ended="" code="" place="" events
    if [ -f "$WORK/pod" ]; then
        # The last time that somebody saw a reason: between two attempts there is none for a moment.
        IFS='|' read -r pod restarts waits message ended code place < <(awk -F '|' '
            $3 != "" && $3 != "ContainerCreating" && $3 != "PodInitializing" { reason = $0 }
            { last = $0 }
            END { print reason == "" ? last : reason }' "$WORK/pod") || true
        case "$waits" in
            ErrImagePull | ImagePullBackOff | InvalidImageName)
                echo "  The image cannot be downloaded. Does the version exist in the registry? A private one needs imagePullSecrets." ;;
            CreateContainerConfigError | CreateContainerError | RunContainerError) echo "  The container cannot be created: $message" ;;
            ContainerCreating | PodInitializing) echo "  The container was still being prepared: a large image, or a volume that does not come." ;;
            *)
                if [ "$ended" == OOMKilled ]; then
                    echo "  It needs more memory than it may have. Raise resources.limits.memory."
                elif [ "${restarts:-0}" != 0 ]; then
                    echo "  The application ends right after the start, with exit code ${code:-unknown}."
                elif [ -n "$place" ]; then
                    echo "  No node has room for the pod: $place"
                elif [ -n "$pod" ]; then
                    echo "  The application runs, but does not get ready. Does it listen on containerPort, and answer probes.readinessPath?"
                fi ;;
        esac
    fi
    # Not those of objects that had some before, which belong to an earlier attempt, and of each kind only the last one.
    events=$(list_events | awk -v name="$NAME" -v before="$WORK/old-events" '
        BEGIN { while ((getline line < before) > 0) { split(line, field); old[field[3]] } }
        !($3 in old) && (index($3, name "-") == 1 || $3 == name) && !/ Failed +Error:/ { last[$3, $4] = $0 }
        END { for (i in last) print last[i] }' |
        sed -E 's/^[^ ]+ +[^ ]+ +//; s/ +/ /g' | cut -c 1-300 | sort -u | tail -n 6) || true
    [ -z "$events" ] || { echo "  What the cluster says:"; printf '  | %s\n' "${events//$'\n'/$'\n'  | }"; hint "$events" | sed 's/^/  /'; }
    if [ -s "$WORK/log" ]; then
        echo "  The last log lines of $pod:"
        cut -c 1-300 "$WORK/log" | sed 's/^/  | /'
    fi
}

# Only an update hears it. On Windows no signal reaches helm at all.
ask_to_stop() {
    [ "$STEP" == upgrade ] && ! command -v cygpath > /dev/null || return 0
    # It listens a moment after its start. The next Ctrl+C must not end this wait.
    (trap '' INT TERM HUP; exec sleep 1) || true
    [ -z "$HELM" ] || kill -INT "$HELM" 2> /dev/null || true
}

# Runs helm for a change, and waits until it has ended, whatever happens. Only "helm upgrade" can be asked to stop, and then goes
# back by itself. Any other would die halfway from Ctrl+C, a closed terminal or a pipeline that is canceled. So helm runs in a
# process group of its own ("set -m"), which these signals do not reach.
run_helm() { # <what it does: upgrade, test, rollback, uninstall> <helm argument>...    what it says goes to a file
    local code last="" seen before=$SIGNALS
    STEP=$1
    CHANGING=yes
    # Nothing may end the script from here on, also no output that nobody reads any more: a version that fails has to be taken back.
    trap '' PIPE
    shift
    set -m
    (trap '' INT HUP; exec helm --kube-context "$CONTEXT" -n "$NAMESPACE" "$@") > "$WORK/helm" 2>&1 < /dev/null &
    HELM=$!
    set +m
    # A signal that came before helm was there
    [ "$SIGNALS" == "$before" ] || ask_to_stop
    while :; do
        seen=$SIGNALS
        code=0
        wait "$HELM" || code=$?
        # helm had ended when the signal came, and its exit code was the one before.
        [ "$code" -ne 127 ] || code=${last:-127}
        [ "$SIGNALS" != "$seen" ] || break
        last=$code
    done
    STEP="" HELM=""
    return "$code"
}

helm_says() {
    local line
    line=$(grep '^Error' "$WORK/helm" | tail -n 1 | cut -c 1-300) || true
    [ -z "$line" ] || echo "  Helm says: $line"
}

# Calls the application through its Service. When that fails, REASON and ADVICE say what is known.
run_test() {
    local code=0 pods pod="" phase="" why=""
    rm -f "$WORK/log"
    run_helm test test "$NAME" --timeout 2m || code=$?
    [ "$code" -ne 0 ] || return 0
    REASON="it got ready, but does not answer through its Service (helm test)"
    ADVICE="In a closed namespace, the values need networkPolicy.enabled: true. Otherwise look at service and containerPort."
    if ! pods=$(k get pods -l "app.kubernetes.io/instance=$NAME" -o 'jsonpath={range .items[*]}{.metadata.name}{"|"}{.status.phase}{"|"}{.status.containerStatuses[0].state.waiting.message}{" "}{.status.conditions[?(@.type=="PodScheduled")].message}{"\n"}{end}' 2> /dev/null); then
        REASON="it got ready, but its test failed (helm test), and the cluster does not say why"
        return 1
    fi
    IFS='|' read -r pod phase why < <(grep -e '^[^|]*-test|' <<< "$pods") || true
    if [ -z "$pod" ] || [ "$phase" == Pending ]; then
        REASON="it got ready, but the pod of helm test could not start, so nobody knows whether it answers through its Service"
        ADVICE="This is about the test and not about the application. The image of this pod is test.image in the values: can the cluster download it?"
        [[ "$why" != *[a-z]* ]] || printf '%s\n' "$why" > "$WORK/log"
    fi
    if [ -n "$pod" ]; then
        [ "$phase" == Pending ] || k logs "$pod" --tail 5 > "$WORK/log" 2> /dev/null || true
        # Helm would leave it behind.
        k delete pod "$pod" --ignore-not-found --wait=false > /dev/null 2>&1 || true
    fi
    return 1
}

test_failed() { # <what has failed>
    echo "ERROR: $1: $REASON."
    [ ! -s "$WORK/log" ] || sed 's/^/  | /' "$WORK/log"
    helm_says
    echo "  $ADVICE"
}

# After a failure: which version is there now?
report_state() { # [no]    "no" when going back has failed as well
    if ! read_release; then
        echo "ATTENTION: the cluster does not say what runs now: $(tail -n 1 <<< "$ANSWER" | cut -c 1-300)"
        echo "  Look as soon as it answers: $0 status $NAME$SUFFIX"
    elif [ -z "$REVISION" ]; then
        echo "$NAME was removed again, because there was no version before."
    elif [ "$STATUS" == deployed ] && [ "${1:-}" != no ]; then
        echo "The version before runs again: ${VERSION_NOW:-?} (revision $REVISION)"
    else
        echo "ATTENTION: $NAME is in the state \"$STATUS\" with ${VERSION_NOW:-?} (revision $REVISION), so going back failed as well. Look at once:"
        echo "  $0 status $NAME$SUFFIX"
        echo "  When it does not work: $(way_out)"
    fi >&2
}

# helm writes down a new revision before it touches anything. Without one, nothing has happened.
stop_when_refused() { # <revision before>
    read_release && [ "$REVISION" == "$1" ] || return 0
    # Without a version before, helm may also have removed again what it had installed. Then it says so.
    [ -n "$1" ] || { grep -q '^Error' "$WORK/helm" && ! grep -qi 'uninstall' "$WORK/helm"; } || return 0
    CHANGING=no
    fail "Helm $([ "$SIGNALS" == 0 ] && echo "refused it" || echo "was interrupted"), and nothing was changed." \
        "$(helm_says | cut -c 3-)" "$(hint "$(cat "$WORK/helm")")"
}

deploy() {
    local before=$REVISION target undo=--atomic undone=yes
    [ "$HELM_MAJOR" -lt 4 ] || undo=--rollback-on-failure
    target=$(working_revision) || true
    target=${target:-$before}
    echo
    echo "Installing. Waiting until the new pods are ready, at most $TIMEOUT"
    start_watching
    BACK_TO=$before
    if ! run_helm upgrade upgrade --install "$NAME" "$CHART" "${VALUES[@]}" --wait "$undo" --timeout "$TIMEOUT" \
        --description "${VERSION:-new settings}, by $(who)" "${EXTRA_OTHER[@]}"; then
        stop_watching
        stop_when_refused "$before"
        {
            if [ "$SIGNALS" == 0 ]; then
                echo "ERROR: $NAME $VERSION did not come up."
                explain
            else
                echo "ERROR: The installation of $NAME $VERSION was interrupted."
            fi
            helm_says
        } >&2
        report_state
        exit 1
    fi
    stop_watching
    if ! run_test; then
        # A signal or a closed terminal must not keep it from going back.
        test_failed "$NAME $VERSION" >&2 || true
        if [ -n "$before" ]; then
            run_helm rollback rollback "$NAME" "$target" --wait --timeout "$TIMEOUT" || undone=no
        else
            run_helm uninstall uninstall "$NAME" --wait --timeout "$TIMEOUT" || undone=no
        fi
        [ "$undone" == yes ] || helm_says >&2 || true
        report_state "$undone"
        exit 1
    fi
    print_result
}

print_result() {
    local route message=""
    # It is done, also when the cluster does not answer this question.
    read_release || true
    echo
    echo "$NAME ${VERSION_NOW:-} is installed in the namespace $NAMESPACE of $CONTEXT (revision ${REVISION:-?})."
    route=$(sed -n 's/^made HTTPRoute //p' "$WORK/references")
    [ -z "$route" ] || message=$(k get httproute "$route" -o 'jsonpath={.status.parents[*].conditions[?(@.status=="False")].message}' 2> /dev/null) || true
    [ -z "$message" ] || look "The Gateway does not take the route: $message"
    if grep -q '^made CronJob ' "$WORK/references"; then
        route=$(sed -n 's/^made CronJob //p' "$WORK/references")
        echo "  Run it now:  kubectl --context $CONTEXT create job -n $NAMESPACE --from=cronjob/$route $route-manual"
    fi
    echo "  Status:      $0 status $NAME$SUFFIX"
    echo "  Log:         $0 logs $NAME$SUFFIX --follow"
    [ "${REVISION:-1}" -le 1 ] || echo "  Go back:     $0 back $NAME$SUFFIX"
}

# The revision to go back to. When the last change failed or was killed: the one that worked last. Otherwise the last one before
# that worked, without versions that somebody, or this script, has taken back already. A revision made by going back is the
# same version as the one it went back to. Going to a newer one afterwards ("back my-app 3") takes nothing back.
revision_before() {
    list_revisions | awk '
        { number[NR] = $1; status[NR] = $2; copy[NR] = $3; at[$1] = NR }
        END {
            if (status[NR] != "deployed") {
                for (i = NR; i >= 1; i--) if (status[i] == "deployed") { print number[i]; exit }
                for (i = NR; i >= 1; i--) if (status[i] == "superseded") { print number[i]; exit }
                exit
            }
            for (i = 1; i <= NR; i++) {
                same[i] = number[i]
                while ((same[i] in at) && copy[at[same[i]]] != "-" && copy[at[same[i]]] != same[i]) same[i] = copy[at[same[i]]]
                newest[same[i]] = i
            }
            for (i = NR; i >= 1; i--) {
                next_one = newest[same[i]] + 1
                if (status[i] != "superseded" || same[i] == same[NR] || (next_one <= NR && copy[next_one] != "-" && at[same[next_one]] < at[same[i]])) continue
                print number[i]; exit
            }
        }'
}

go_back() {
    local target=$1 old lost before
    can_confirm
    need_release
    before=$REVISION
    [ -n "$target" ] || target=$(revision_before) || fail "The cluster does not say which versions of $NAME there were." "Try again, or see: $0 history $NAME$SUFFIX"
    if [ -z "$target" ]; then
        [ "$STATUS" == deployed ] || fail "No installation of $NAME has worked, so there is no version to go back to." \
            "Instead: $0 uninstall $NAME$SUFFIX, which keeps the volumes, and then install it again"
        fail "There is no other version of $NAME to go back to. One that was taken back before does not count." \
            "See: $0 history $NAME$SUFFIX" "You can name any of them by its number: $0 back $NAME REVISION$SUFFIX"
    fi
    old=$(version_of "$target")
    [ -n "$old" ] || fail "$NAME has no revision $target." "See: $0 history $NAME$SUFFIX"
    objects_of "$before" "$WORK/now"
    objects_of "$target" "$WORK/next"
    lost=$(lost_claims "$WORK/now" "$WORK/next")
    [ -z "$lost" ] || fail "Going back to $old (revision $target) would delete the volume claim $lost, with its data." \
        "That version did not have it. First mark it, so that it stays, and then go back to revision $target by its number:" \
        "  $0 update $NAME ${VERSION_NOW:-VERSION}$SUFFIX -- --set persistence.keepOnUninstall=true" "  $0 back $NAME $target$SUFFIX"
    echo "$NAME in the cluster $CONTEXT, namespace $NAMESPACE: from ${VERSION_NOW:-?} (revision $REVISION) back to $old (revision $target)"
    [ -n "$1" ] || echo "Another version: find its number with $0 history $NAME$SUFFIX, then $0 back $NAME REVISION$SUFFIX"
    echo "Only the application goes back, not its data: the old version has to understand what the new one has written."
    confirm "Go back in the cluster $CONTEXT?"
    start_watching
    if ! run_helm rollback rollback "$NAME" "$target" --wait --timeout "$TIMEOUT"; then
        stop_watching
        stop_when_refused "$before"
        { echo "ERROR: $old did not come up."; explain; helm_says; } >&2
        report_state no
        exit 1
    fi
    stop_watching
    if ! run_test; then
        test_failed "$old runs again" >&2
        echo "  See: $0 logs $NAME$SUFFIX" >&2
        exit 1
    fi
    read_release || true
    echo "$NAME runs $old again (revision ${REVISION:-?})."
    echo "Write this version into Git as well. Otherwise the next run of the pipeline brings the other one back."
}

uninstall() {
    local claims
    can_confirm
    need_release
    # Only what is marked with "keep" survives. Data is never deleted here.
    objects_of "$REVISION" "$WORK/now"
    printf -- '---\n' > "$WORK/next"
    claims=$(lost_claims "$WORK/now" "$WORK/next")
    [ -z "$claims" ] || fail "The values say persistence.keepOnUninstall: false, so this would delete the data of $NAME in the volume claim $claims." \
        "Set it to true and update first. If the data may really go: helm uninstall $NAME -n $NAMESPACE --kube-context $CONTEXT"
    echo "This removes $NAME ${VERSION_NOW:-} from the cluster $CONTEXT, namespace $NAMESPACE."
    confirm "Remove it?"
    if ! run_helm uninstall uninstall "$NAME" --wait --timeout "$TIMEOUT"; then
        {
            echo "ERROR: $NAME was not removed completely. Its volumes are still there."
            helm_says
            if ! read_release; then
                echo "  The cluster does not say what is left. Look as soon as it answers: $0 status $NAME$SUFFIX"
            elif [ -n "$REVISION" ]; then
                echo "  It is in the state \"$STATUS\". Remove the rest with the same command: $0 uninstall $NAME$SUFFIX"
            fi
            echo "  What is left: kubectl --context $CONTEXT get all -n $NAMESPACE -l app.kubernetes.io/instance=$NAME"
        } >&2
        exit 1
    fi
    echo "$NAME was removed. The namespace, the Secrets you created and the volumes are still there."
    claims=$(k get pvc -l "app.kubernetes.io/instance=$NAME" -o 'jsonpath={.items[*].metadata.name}' 2> /dev/null) || true
    [ -z "$claims" ] || printf '%s\n' "  Its data is in the volume claim $claims, and an installation with the same name uses it again." \
        "  Delete it for ever: kubectl --context $CONTEXT delete pvc $claims -n $NAMESPACE"
}

# ---------------------------------------------------------------------------------------------------------------------
# Looking
# ---------------------------------------------------------------------------------------------------------------------

show_status() {
    local kind objects ready=yes wanted available copies jobs
    need_release
    echo "$NAME ${VERSION_NOW:-?} in the namespace $NAMESPACE of $CONTEXT (revision $REVISION, $STATUS)"
    for kind in deployment cronjob pods hpa service httproute ingress pvc; do
        # One by one: a cluster without the Gateway API does not know httproute, and then shows nothing at all.
        objects=$(k get "$kind" -l "app.kubernetes.io/instance=$NAME" 2> /dev/null) || continue
        [ -z "$objects" ] || printf '\n%s\n%s\n' "$kind" "$objects"
    done
    if ! copies=$(k get deployment -l "app.kubernetes.io/instance=$NAME" -o 'jsonpath={range .items[*]}{.spec.replicas} {.status.availableReplicas}{"\n"}{end}' 2> "$WORK/answer") ||
        ! jobs=$(k get cronjob -l "app.kubernetes.io/instance=$NAME" -o name 2> "$WORK/answer"); then
        fail "The cluster does not say whether $NAME works." "$(tail -n 1 "$WORK/answer")"
    fi
    while read -r wanted available; do
        [ -z "$wanted" ] || [ "${available:-0}" -ge "$wanted" ] || ready=no
    done <<< "$copies"
    [ -n "$copies$jobs" ] || ready=no
    echo
    if [ "$ready" == yes ] && [ "$STATUS" == deployed ] && [ -z "$copies" ]; then
        echo "It is a job, and starts by its schedule. The log of the last runs: $0 logs $NAME$SUFFIX"
    elif [ "$ready" == yes ] && [ "$STATUS" == deployed ]; then
        echo "All copies work."
    else
        echo "Not all copies work. Why: $0 logs $NAME$SUFFIX, and: kubectl --context $CONTEXT describe pods -n $NAMESPACE -l app.kubernetes.io/instance=$NAME"
        exit 1
    fi
}

show_logs() {
    local options=(--tail 100)
    [ "$FOLLOW" == no ] || options+=(--follow)
    need_release
    k logs -l "app.kubernetes.io/instance=$NAME" --all-containers --prefix --max-log-requests 50 "${options[@]}"
}

# ---------------------------------------------------------------------------------------------------------------------

# shellcheck disable=SC2329 # the trap below calls it
interrupted() {
    local message="Interrupted, but the change is made already."
    SIGNALS=$((SIGNALS + 1))
    if [ "$CHANGING" == no ]; then
        case "$COMMAND" in install | update | back | uninstall) echo "Interrupted. Nothing was changed." >&2 ;; esac
        exit 2
    fi
    # Nothing may end the script now, or helm would go on alone: no output that is gone, with the terminal or with "| tee" ...
    trap '' PIPE
    case "$STEP" in
        upgrade)
            if command -v cygpath > /dev/null; then
                message="Interrupted, but helm cannot be asked to stop on Windows. Waiting until the new version works, or $TIMEOUT are over and helm goes back."
            elif [ -n "$BACK_TO" ]; then
                message="Interrupted. Helm stops, and brings the version before back. Please wait."
            else
                message="Interrupted. Helm stops, and removes what it has installed. Please wait."
            fi ;;
        test) message="Interrupted, but the new version is installed already. Waiting for its test, at most 2 minutes." ;;
        rollback) message="Interrupted, but going back cannot stop halfway. Waiting until it is done, at most $TIMEOUT." ;;
        uninstall) message="Interrupted, but removing cannot stop halfway. Waiting until it is done, at most $TIMEOUT." ;;
    esac
    { echo; } 2> /dev/null || exec > /dev/null
    { echo "$message" >&2; } || exec 2> /dev/null
    ask_to_stop
    # ... and not what the signal has left as the last status, which "set -e" would look at.
    return 0
}

# shellcheck disable=SC2329 # the trap below calls it
on_exit() {
    local status=$?
    stop_watching
    rm -rf "$WORK"
    # A command that ended with 2 for a reason of its own
    [ "$CHANGING" == no ] || [ "$status" -ne 2 ] || status=1
    exit "$status"
}

print_help() { sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "${BASH_SOURCE[0]}"; }

# What comes after "--" goes to helm only. With another cluster or account there, kubectl would check one and helm change another.
refuse_other_cluster() { # <option>
    case "$1" in
        -n | -n?* | --namespace | --namespace=*) fail "${1%%=*} belongs before the two hyphens, because kubectl needs it as well." "Write: $0 $COMMAND $NAME ... --namespace NAME" ;;
        --kube-context | --kube-context=*) fail "${1%%=*} would only count for helm and not for kubectl." "Write before the two hyphens: --context NAME" ;;
        --kubeconfig | --kubeconfig=*) fail "${1%%=*} would only count for helm and not for kubectl." "Name the file for both: KUBECONFIG=FILE $0 $COMMAND $NAME ..." ;;
        --dry-run | --dry-run=*) fail "With ${1%%=*}, helm would change nothing, and this script would say that it is done." "To see whether everything fits: $0 check $NAME ..." ;;
        -h | --help) fail "With $1, helm would change nothing." "Its options: helm upgrade --help" ;;
        --kube-*) fail "${1%%=*} would only count for helm and not for kubectl." \
            "Write the address and the account into a context (kubectl config set-context), and name it before the two hyphens: --context NAME" ;;
    esac
}

main() {
    [ "$((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))" -ge 404 ] || fail "This needs Bash 4.4 or later, and this is ${BASH_VERSION%%(*}." \
        "On macOS: brew install bash, and open a new terminal." \
        "On Linux: run it on a newer system, such as Ubuntu 18.04, Debian 10 or RHEL 8. It may be any computer with access to the cluster."
    local position=() version version_argument
    COMMAND="" SIGNALS=0 STEP="" HELM="" BACK_TO=""
    NAME="" VERSION="" NAMESPACE="" CONTEXT="" CONTEXT_OPTION="" FILES=() TIMEOUT=5m YES=no FOLLOW=no POD_SECURITY=""
    # What comes after "--": all of it, what belongs to the values, and the rest
    EXTRA=() EXTRA_VALUES=() EXTRA_OTHER=()
    case "$#:${1:-}" in 1:-h | 1:--help | *:help) print_help; exit 0 ;; esac
    while [ "$#" -gt 0 ]; do
        case "$1" in
            # 0 would say that the command was done.
            -h | --help) fail "$1 stands alone. Nothing was changed." "See: $0 help" ;;
            --namespace=* | --values=* | --context=* | --timeout=*) set -- "${1%%=*}" "${1#*=}" "${@:2}"; continue ;;
            -n | --namespace | -f | --values | --context | --timeout)
                [ "$#" -ge 2 ] || fail "$1 needs a value." "See: $0 help"
                [ -n "$2" ] || fail "$1 is empty." "Is it a variable that is not set?"
                case "$1" in
                    -n | --namespace) NAMESPACE=$2 ;;
                    -f | --values) FILES+=("$2") ;;
                    --context) CONTEXT_OPTION=$2 ;;
                    --timeout) TIMEOUT=$2 ;;
                esac
                shift ;;
            --yes) YES=yes ;;
            --follow) FOLLOW=yes ;;
            --) shift; EXTRA=("$@"); break ;;
            -*) fail "Unknown option $1." "Options for helm come after two hyphens: -- $1" "See: $0 help" ;;
            *) position+=("$1") ;;
        esac
        shift
    done
    COMMAND=${position[0]:-}
    case "$COMMAND" in
        check | install | update | status | logs | history | back | uninstall) ;;
        '') fail "What should happen?" "See: $0 help" ;;
        *) fail "There is no command '$COMMAND'." "There are: check, install, update, status, logs, history, back, uninstall, help" ;;
    esac
    NAME=${position[1]:-}
    [ -n "$NAME" ] || fail "Which application?" "For example: $0 $COMMAND my-app"
    [[ "$NAME" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ && "${#NAME}" -le 52 ]] ||
        fail "'$NAME' cannot be a name in Kubernetes." "Small letters, digits and hyphens, at most 52, such as my-app"
    [ "${#position[@]}" -le 3 ] || fail "Too much: '${position[3]}'." "See: $0 help"
    version=${position[2]:-}
    version_argument=$version
    [ "${#position[@]}" -lt 3 ] || [ -n "$version" ] || fail "The version is empty." "Is it a variable that is not set?"
    case "$COMMAND" in
        check | install | update)
            [ -n "$version" ] || [ "$COMMAND" == check ] || fail "Which version?" "For example: $0 $COMMAND $NAME 1.2.3"
            [ -z "$version" ] || [[ "$version" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ && "$version" == *[0-9]* ]] ||
                fail "'$version' is not a version such as 1.4.0"
            VERSION=$version ;;
        back) [[ "$version" =~ ^([1-9][0-9]*)?$ ]] || fail "'$version' is not a revision." "See the numbers with: $0 history $NAME" ;;
        *) [ -z "$version" ] || fail "'$COMMAND' takes no version." ;;
    esac
    [[ "$TIMEOUT" =~ ^([0-9]+[smh])+$ ]] || fail "--timeout is a time such as 90s or 5m, not '$TIMEOUT'."
    NAMESPACE=${NAMESPACE:-$NAME}
    [[ "$NAMESPACE" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ && "${#NAMESPACE}" -le 63 ]] || fail "'$NAMESPACE' cannot be a namespace."
    for version in "${!FILES[@]}"; do
        [ -f "${FILES[$version]}" ] || fail "There is no file ${FILES[$version]}."
        FILES[version]=$(native "${FILES[$version]}")
    done
    # Several files have a colon between them here, and a semicolon on Windows.
    if [[ "${KUBECONFIG:-}" == /* ]] && command -v cygpath > /dev/null; then KUBECONFIG=$(cygpath -amp "$KUBECONFIG"); fi

    set -- "${EXTRA[@]}"
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --set | --set-string | --set-json | --set-literal | --set-file | -f | --values)
                [ "$#" -ge 2 ] || fail "$1 needs a value."
                case "$1" in
                    --set-file | -f | --values) EXTRA_VALUES+=("$1" "$(native_list "$2")") ;;
                    *) EXTRA_VALUES+=("$1" "$2") ;;
                esac
                shift ;;
            --set-file=* | --values=*) EXTRA_VALUES+=("${1%%=*}" "$(native_list "${1#*=}")") ;;
            --set=* | --set-string=* | --set-json=* | --set-literal=*) EXTRA_VALUES+=("$1") ;;
            *) refuse_other_cluster "$1"; EXTRA_OTHER+=("$1") ;;
        esac
        shift
    done

    case "$COMMAND" in
        check | install | update) ;;
        *) [ "${#EXTRA[@]}" -eq 0 ] || fail "Options for helm after the two hyphens count only for check, install and update, not for $COMMAND: ${EXTRA[*]}" "See: $0 help" ;;
    esac

    # helm reads these variables and kubectl does not, so the two could look at different clusters.
    for version in "${!HELM_KUBE@}" HELM_NAMESPACE; do
        [ -z "${!version:-}" ] || echo "NOTE: The variable $version does not count here. Use --context and --namespace." >&2
        unset "$version"
    done

    type -P kubectl > /dev/null || fail "kubectl is not installed. See https://kubernetes.io/docs/tasks/tools/"
    type -P helm > /dev/null || fail "helm is not installed. See https://helm.sh/docs/intro/install/"
    version=$(helm version --template '{{.Version}}' 2> /dev/null) || version=""
    [[ "$version" =~ ^v([0-9]+)\.([0-9]+) ]] || fail "helm does not say which version it is." "Try: helm version"
    HELM_MAJOR=${BASH_REMATCH[1]}
    [ "$HELM_MAJOR" -ge 3 ] || fail "helm $version is too old. This needs helm 3 or 4."
    DRY_RUN=--dry-run=server
    [ "$HELM_MAJOR" -ge 4 ] || [ "${BASH_REMATCH[2]}" -ge 13 ] || DRY_RUN=--dry-run
    CONTEXT=$CONTEXT_OPTION
    if [ -z "$CONTEXT" ]; then
        CONTEXT=$(kubectl config current-context 2> /dev/null) || fail "kubectl knows no cluster." \
            "See: kubectl config get-contexts. In a pipeline, KUBECONFIG names the file with the access"
    elif ! kubectl config get-contexts "$CONTEXT" > /dev/null 2>&1; then
        fail "kubectl knows no cluster '$CONTEXT'." "There are: $(kubectl config get-contexts -o name 2> /dev/null | paste -sd ' ' -)"
    fi
    # What the commands in an advice need in addition
    SUFFIX=""
    [ "$NAMESPACE" == "$NAME" ] || SUFFIX+=" -n $NAMESPACE"
    [ -z "$CONTEXT_OPTION" ] || SUFFIX+=" --context $CONTEXT"

    WATCHER=""
    WORK=$(mktemp -d)
    # Git Bash on Windows: kubectl and helm do not know the path /tmp.
    if command -v cygpath > /dev/null; then WORK=$(cygpath -m "$WORK"); fi
    trap on_exit EXIT
    trap interrupted INT TERM HUP

    case "$COMMAND" in
        check | install | update)
            [ "$COMMAND" == check ] || can_confirm
            echo "$NAME${VERSION:+ $VERSION} in the cluster $CONTEXT, namespace $NAMESPACE"
            run_checks
            if [ "$FIXES" -gt 0 ]; then
                echo
                echo "$FIXES to fix. Nothing was changed."
                exit 2
            fi
            [ "$COMMAND" != check ] || { echo; echo "Nothing to fix."; exit 0; }
            confirm "Install $NAME $VERSION in the cluster $CONTEXT, namespace $NAMESPACE?"
            deploy ;;
        status) show_status ;;
        logs) show_logs ;;
        history) need_release; h history "$NAME" ;;
        back) go_back "$version_argument" ;;
        uninstall) uninstall ;;
    esac
}

main "$@"
