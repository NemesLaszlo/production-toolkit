# Production on Kubernetes

From an empty, managed cluster to an application that runs, is watched and can be restored. Follow it from top to
bottom. Each step says why it is there, what to do, and how to see that it worked.

The example is a web application called `my-app` at `app.example.com`. The files are in
[`kubernetes/`](../../kubernetes) and [`helm/`](../../helm). Copy them into a repository of your own, change them there
and review changes like code: this repository is then your documentation of the cluster.

![A managed cluster with a namespace each for the gateways, staging, production, monitoring and backup](../diagrams/kubernetes-production.png)

| Step | Who usually does it | How often |
|---|---|---|
| [1 Before you start](#1-before-you-start) | Platform team | Once for each cluster |
| [2 Namespace and rights](#2-namespace-and-rights) | Platform team | Once for each application and environment |
| [3 Secrets](#3-secrets) | Platform team and developers | Once for each application and environment |
| [4 Gateway and certificate](#4-gateway-and-certificate) | Platform team | Once for each cluster, then one name for each application |
| [5 Values](#5-values-for-staging-and-production) | Developers | Once, then with every change |
| [6 Install](#6-install) | Developers | Once by hand, then the pipeline |
| [7 Check the network rules](#7-check-the-network-rules) | Platform team | Once for each cluster |
| [8 Monitoring and logs](#8-monitoring-and-logs) | Platform team | Once for each cluster, alerts for each application |
| [9 Backup and restore](#9-backup-and-restore) | Whoever answers for the data | Once, and a test every few months |
| [10 Update from a pipeline](#10-update-from-a-pipeline) | Developers | Every release |
| [11 Go back](#11-go-back) | Whoever is on call | When needed |
| [12 Node and cluster updates](#12-node-and-cluster-updates) | Platform team | Every few months |
| [13 Before the first users](#13-before-the-first-users) | Everybody together | Once |

At the end: [what this guide does not decide for you](#what-this-guide-does-not-decide-for-you). Firewall requests, proxies, own
certificates and servers without internet: [In a company](company.md).

## 1 Before you start

**Do you need Kubernetes?** For one application on one server, a container run by systemd is easier to operate. See
[Which way to run it](../choosing.md).

You need:

- **A managed cluster** (EKS, AKS, GKE or similar) with **Kubernetes 1.35 to 1.37**. The chart also runs on 1.38, but
  Envoy Gateway 1.10 from step 4 is not tested with it yet. Kubernetes supports a version for about 14 months: 1.35 until
  the end of February 2027, so take 1.36 or 1.37 for a new cluster. 1.34 gets no fixes any more.
- **Nodes in three zones**, so that the failure of one data centre does not stop everything. At least one more node than
  the application needs, for updates.
- **A network plugin that enforces network policies.** On many managed clusters this is a setting that is hard to change
  later, so choose it when the cluster is created. Step 7 tests it.
- **Encryption of Secrets at rest**, with a key of your cloud. By default, Kubernetes stores them unencrypted.
- **A private registry** in the same cloud, that scans images. Nodes should read from it with their own identity.
- **People who sign in with their company account**, and not with a shared file.
- **Tools** on your computer: `kubectl`, not more than one version away from the cluster, and `helm` 4. With Helm 3,
  write `--atomic` instead of `--rollback-on-failure`: Helm 4 has renamed it.

The image has to fit, too: it runs as a user with a number other than 0, listens on a port above 1024, writes only into
folders you name, ends on SIGTERM, and answers one address when it is ready and one when it is alive.
[Problems](../kubernetes.md#problems) has the usual obstacles.

**It worked when** the nodes are ready, in different zones, and you are talking to the right cluster:

```bash
kubectl config current-context
kubectl get nodes -L topology.kubernetes.io/zone
kubectl get storageclass
```

## 2 Namespace and rights

A namespace of its own for each application and environment keeps mistakes small: rights, limits and network rules end
at its border. Staging and production are better in two clusters. In one cluster, use two namespaces, for example
`my-app-staging` and `my-app`.

1. Change the name in [`kustomization.yaml`](../../kubernetes/namespace/kustomization.yaml), the numbers in `quota.yaml`
   and the group in `readers.yaml`.
2. Look at the result, then apply it:

```bash
kubectl kustomize kubernetes/namespace
kubectl apply -k kubernetes/namespace
```

**It worked when** a pod without security settings is refused, and the pipeline account can do its work and no more:

```bash
kubectl run test -n my-app --image=busybox:1.38.0 -- true      # must fail: violates PodSecurity "restricted"

DEPLOYER=system:serviceaccount:my-app:deployer
kubectl auth can-i create deployments -n my-app --as $DEPLOYER                     # yes
kubectl auth can-i create pods --subresource=exec -n my-app --as $DEPLOYER         # no
kubectl auth can-i update resourcequotas -n my-app --as $DEPLOYER                  # no
kubectl auth can-i list pods -n default --as $DEPLOYER                             # no
```

## 3 Secrets

Passwords do not belong in Git, in the values of the chart or in the image. The chart never creates a Secret. It only
names one, in `envFromSecrets`.

| Way | Good for | Know that |
|---|---|---|
| **External Secrets**: copies from a vault | Companies that have a vault. Recommended | The vault records who reads what, and a changed password arrives by itself |
| **Sealed Secrets**: encrypted in Git | Teams without a vault | Back up the key of the controller, or nobody can ever read them again |
| **`kubectl create secret`** | The start, a single application | Nobody knows later who set it, so write down where the original is |

**The minimum**, from a file that is not in Git:

```bash
kubectl create secret generic my-app -n my-app --from-env-file=my-app.env
```

**With a vault**, install the operator once for each cluster. Then change
[`external-secret.yaml`](../../kubernetes/secrets/external-secret.yaml), which is an example for AWS, for your vault:

```bash
helm upgrade --install external-secrets external-secrets --repo https://charts.external-secrets.io --version 3.0.0 \
  --namespace external-secrets --create-namespace --wait
kubectl apply -f kubernetes/secrets/external-secret.yaml
```

Better than any password is none: the clouds can give a pod an identity, and the database or storage accepts it. See
`serviceAccount.annotations` in [`values.yaml`](../../helm/service/values.yaml).

**It worked when** the Secret exists and has the right keys. This shows the names and not the values:

```bash
kubectl describe secret my-app -n my-app
kubectl get externalsecret -n my-app           # with a vault: SecretSynced, True
```

Pods read variables only when they start. After a change: `kubectl rollout restart deployment/my-app -n my-app`.

## 4 Gateway and certificate

One entrance for all applications, with HTTPS in one place. The Gateway API is the successor of Ingress. This guide uses
Envoy Gateway, because it runs on every cluster. If your cloud has a controller of its own, you can use that: skip the
first command, and take its class in `gateway.yaml`.

Install the controller, and then cert-manager, which gets and renews the certificates. In this order, because
cert-manager looks for the Gateway API only when it starts:

```bash
helm upgrade --install envoy-gateway oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 \
  --namespace envoy-gateway-system --create-namespace --wait
helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.22.0 \
  --namespace cert-manager --create-namespace --wait \
  --set crds.enabled=true --set config.gatewayAPI.enabled=true
```

Write your host names into [`gateway.yaml`](../../kubernetes/gateway/gateway.yaml), one listener for each, and apply the
folder:

```bash
kubectl apply -k kubernetes/gateway
kubectl get gateway public -n gateways         # the column ADDRESS has the address of the load balancer
```

Point the DNS name at this address: an A record for an IP address, a CNAME for a name. Then wait for the certificate. It
comes from the test issuer of Let's Encrypt, which no browser trusts. When it is there, change `letsencrypt-staging` to
`letsencrypt-production` in `gateway.yaml` and apply the folder again.

Let's Encrypt calls your name on port 80, from the internet. For an application that only your own network reaches, use
[another issuer](https://cert-manager.io/docs/configuration/), or a certificate from your company.

**It worked when** the Gateway is programmed, the certificate is ready, and HTTP leads to HTTPS. The answer 404 is right
as long as no application is installed:

```bash
kubectl get gateway,certificate -n gateways    # PROGRAMMED True, READY True
curl -sI http://app.example.com                # 301, location: https://...
curl -sI https://app.example.com
```

If the certificate does not get ready: `kubectl describe challenge -n gateways` says what Let's Encrypt saw.

## 5 Values for staging and production

What is the same in both belongs in one file, and only the difference in the other two. Staging that differs a lot from
production proves nothing about it.

Copy [`helm/examples/production/`](../../helm/examples/production) into the repository of your application:

| File | Content |
|---|---|
| [`common.yaml`](../../helm/examples/production/common.yaml) | Image, port, probes, memory, Gateway, closed network |
| [`staging.yaml`](../../helm/examples/production/staging.yaml) | Two copies, its host name, its database |
| [`production.yaml`](../../helm/examples/production/production.yaml) | Three to ten copies, its host name, its database |

Decide on these five in any case:

- **Probes.** `readinessPath` may ask the database. `livenessPath` must not: otherwise a short failure of the database
  restarts every copy.
- **Memory.** Measure it under load with `kubectl top pod`, and set the limit about a third higher.
- **Copies.** Three for production. Then one can be updated while another fails. With a disk (`persistence`), only one
  is possible: plan for a gap at every update, or keep the data in a managed database.
- **Network.** `networkPolicy.egress` lists what the application may reach. Everything that is missing there is blocked,
  except for DNS and the pods of the same namespace, which decide with their own policy whom they let in.
- **Quota.** The largest number of copies, plus one for updates, has to fit into the quota of step 2.

**It worked when** both environments render, and the difference between them is only what you expect:

```bash
V=helm/examples/production                     # or the folder of your copy
helm template my-app helm/service -f $V/common.yaml -f $V/staging.yaml --set image.tag=1.2.3 > /tmp/staging.yaml
helm template my-app helm/service -f $V/common.yaml -f $V/production.yaml --set image.tag=1.2.3 > /tmp/production.yaml
diff /tmp/staging.yaml /tmp/production.yaml
```

## 6 Install

The first time by hand, in staging, then in production. `--wait` waits until the new pods are ready, and
`--rollback-on-failure` puts the old state back when they do not get ready in time.

```bash
V=helm/examples/production                     # or the folder of your copy
helm upgrade --install my-app helm/service --namespace my-app \
  -f $V/common.yaml -f $V/production.yaml --set image.tag=1.2.3 \
  --rollback-on-failure --wait --timeout 5m
```

[`deploy.sh`](../deploy/kubernetes.md) does the same with one command, checks the cluster before, and shows the reason when it
fails: `./kubernetes/deploy.sh install my-app 1.2.3 -f $V/common.yaml -f $V/production.yaml`.

Do not use `--create-namespace` here. It hides a typing error in the name, and creates a namespace without the rules of
step 2.

**It worked when** all of these say so:

```bash
helm test my-app -n my-app                     # Phase: Succeeded
kubectl get pods -n my-app -o wide             # all READY, on different nodes
kubectl get hpa -n my-app                      # a number under TARGETS
kubectl get httproute my-app -n my-app -o jsonpath='{.status.parents[*].conditions[*].reason}'   # Accepted ResolvedRefs
curl -sI https://app.example.com               # 200, and a certificate that is trusted
```

`<unknown>` under TARGETS: the cluster has no [metrics-server](https://github.com/kubernetes-sigs/metrics-server), and
the autoscaler does nothing. The error 503 or 504 from outside, while `helm test` works: `networkPolicy.allowFrom` does
not name the namespace in which the proxies run.

## 7 Check the network rules

Kubernetes accepts network policies even when nothing enforces them, and does not say so. Only a test shows it.

From another namespace, a connection to the application must fail:

```bash
kubectl run probe -n default --rm -i --restart=Never --image=busybox:1.38.0 -- \
  wget -q -T 5 -O - http://my-app.my-app
```

**It worked when** this ends with `download timed out`. If it prints a page, or an error of your application such as
`404 Not Found`, the cluster does not enforce the rules: see its documentation for the setting. The same way, look into
the log of the application for connections that it needs and that `egress` does not list.

## 8 Monitoring and logs

You want to hear of a failure before your users call. Prometheus collects the numbers and raises the alerts. If your
company has a monitoring system, use that one, and take over the seven rules from
[`alerts.yaml`](../../kubernetes/monitoring/alerts.yaml).

```bash
helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack --version 96.9.5 \
  --namespace monitoring --create-namespace --wait
# The end dates of the certificates:
helm upgrade cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.22.0 \
  --namespace cert-manager --reuse-values --wait \
  --set prometheus.servicemonitor.enabled=true --set prometheus.servicemonitor.labels.release=monitoring
kubectl apply -f kubernetes/monitoring/alerts.yaml
```

| Alert | Means |
|---|---|
| `AppDown` | No pod works |
| `AppCrashLoop` | The application ends after every start |
| `AppNotEnoughPods` | Fewer copies than wanted, for ten minutes |
| `AppJobFailed`, `AppJobMissed` | A job failed, or did not start at all |
| `AppVolumeNearlyFull` | Less than 15 % of a disk is free |
| `CertificateExpiresSoon` | The renewal does not work |

Three things are still missing:

- **Somebody who gets the alerts.** Set a receiver, such as e-mail or a chat, in the `alertmanager.config` of the chart.
  Without one, alerts are only visible on a page that nobody looks at.
- **A check from outside.** Everything above runs in the cluster, and says nothing when the whole cluster or its network
  is gone. Let a service outside call `https://app.example.com` every minute.
- **Logs that stay.** `kubectl logs` shows only pods that still exist. The application writes to standard output, and
  the logging of your cloud or an agent such as Fluent Bit collects it. Decide how long to keep logs, and what must not
  be in them.

**It worked when** a failure on purpose reaches a person. A job that fails is enough, and disturbs nobody. In staging,
with an `alerts.yaml` for its namespace:

```bash
helm install alarm helm/service -n my-app-staging --set image.repository=busybox --set image.tag=1.38.0 \
  --set podSecurityContext.runAsUser=10001 --set 'schedule=0 0 1 1 *' --set 'command={sh,-c,exit 1}'
kubectl create job --from=cronjob/alarm alarm-test -n my-app-staging
# After a few minutes, AppJobFailed arrives. Then:
helm uninstall alarm -n my-app-staging && kubectl delete job alarm-test -n my-app-staging --ignore-not-found
```

## 9 Backup and restore

Files in Git bring back the application, but not its data. Decide two numbers with the people who own the data: how much
of it may be lost (RPO), and how long the restore may take (RTO).

**A database** has its own way to make a consistent backup. Use a managed database with point-in-time restore, and
delete protection. A snapshot of the disk of a running database is only the second-best choice.

**Volumes** are backed up by [Velero](https://velero.io/docs/v1.19/), together with the objects of the namespace. It
needs a bucket and an identity that may write to it: follow the guide for
[your cloud](https://velero.io/docs/v1.19/supported-providers/), and install it with
`--features=EnableCSI --use-node-agent`. The cluster also needs a VolumeSnapshotClass, which
`kubectl get volumesnapshotclass` lists.

```bash
velero schedule create my-app --schedule "0 2 * * *" --include-namespaces my-app --ttl 720h --snapshot-move-data
velero backup create my-app-first --from-schedule my-app --wait
```

`--snapshot-move-data` copies the data into the bucket. Without it, the snapshot stays next to the disk in some clouds,
and is lost with it. The bucket belongs in another account or region, encrypted, and with protection against deletion: otherwise,
an attacker in a compromised cluster could also delete the backups.

**It worked when** a restore has worked, and not before. Restore only the volumes, into another namespace. A complete
copy would start working: it would run the jobs a second time, and take requests and messages away from the real one.

```bash
velero backup describe my-app-first --details                     # Phase: Completed
velero restore create --from-backup my-app-first --namespace-mappings my-app:my-app-restored \
  --include-resources persistentvolumeclaims,persistentvolumes --wait
kubectl get pvc -n my-app-restored
```

Start a pod that only sleeps, and look at the data. `my-app` is the name of the claim:

```bash
helm install look helm/service -n my-app-restored --set image.repository=busybox --set image.tag=1.38.0 \
  --set podSecurityContext.runAsUser=10001 --set 'command={sleep,infinity}' --set service.enabled=false \
  --set persistence.enabled=true --set persistence.existingClaim=my-app --wait
kubectl exec -n my-app-restored deployment/look -- ls -l /data
```

Write down how long it took, and delete the namespace `my-app-restored`. Repeat this every few months.

**Without Velero**, and for a single volume, a snapshot of the cloud is the minimum. The chart keeps the claim when it
is uninstalled, but deleting the namespace deletes it, and usually the data with it.

## 10 Update from a pipeline

People who change production by hand leave no trace, and forget a step. A pipeline always does the same.

![A new pod starts next to the old ones. When it is ready, an old one goes. When it never gets ready, the update stops](../diagrams/kubernetes-update.png)

```text
commit → test → build the image, scan it, push it with a fixed version → staging → helm test → approval → production
```

The step for one environment. `$VERSION` is the tag of the image that was tested, never `latest`:

```bash
V=helm/examples/production                     # or the folder of your copy
helm upgrade --install my-app helm/service --namespace my-app \
  -f $V/common.yaml -f $V/production.yaml --set image.tag="$VERSION" \
  --rollback-on-failure --wait --timeout 5m
helm test my-app -n my-app --logs || { helm rollback my-app -n my-app --wait; exit 1; }
```

The last line matters: a version can be ready and still fail the test, and then nothing else puts the old one back.

**How the pipeline signs in**, the best way first:

1. With its own identity from your cloud (OIDC). Nothing is stored that can be stolen. Give the group the role
   `deployer`: [`deployer.yaml`](../../kubernetes/namespace/deployer.yaml) shows where.
2. With a tool in the cluster that reads Git, such as Argo CD or Flux. Then no access from outside is needed at all.
3. With a token of the account `deployer` that somebody renews:
   `kubectl create token deployer -n my-app --duration=1h`. The cluster may shorten the duration.

The pipeline should only accept the approved branch, and production should need the approval of a second person. Whoever
can change the pipeline can change production.

**It worked when** a version that cannot start leaves the old one running. Try it in staging with a tag that does not
exist. The command ends with an error, and:

```bash
helm history my-app -n my-app                  # the last line: deployed, Rollback to ...
kubectl get pods -n my-app                     # the old pods, still running
```

## 11 Go back

When a new version starts but does the wrong thing, go back first and look for the reason afterwards.

```bash
helm history my-app -n my-app
helm rollback my-app <revision> -n my-app --wait
```

Then set the old version in Git as well. Otherwise the next run of the pipeline brings the bad one back.

This changes the application and not its data. If the new version has changed the database, the old one may not be able
to read it. Change a database in steps that the version before can live with: [What a rollback cannot
do](../operations.md#what-a-rollback-cannot-do).

**It worked when** `helm test my-app -n my-app` succeeds, and
`kubectl get deployment my-app -n my-app -o jsonpath='{.spec.template.spec.containers[0].image}'` shows the old version.

## 12 Node and cluster updates

Nodes are replaced regularly, for security fixes. The application survives this without a gap if it has two or more
copies: the PodDisruptionBudget of the chart lets only one pod go at a time.

Try it with one node, outside of the busy hours:

```bash
kubectl get pdb -n my-app                                          # ALLOWED DISRUPTIONS is at least 1
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
kubectl uncordon <node>
```

For a new version of Kubernetes:

1. Read what it removes, and check that Envoy Gateway, cert-manager and the others support it.
2. Update these first, then the cluster, one minor version at a time, and then the nodes. Staging before production.
3. Raise `enforce-version` in [`namespace.yaml`](../../kubernetes/namespace/namespace.yaml).

Let a tool such as Renovate or Dependabot propose new versions of images and charts, so that nobody has to remember it.

**It worked when** the check from outside (step 8) saw no failure during the drain.

## 13 Before the first users

Every line has a command that proves it. A line without a proof is not done.

| Done when | Proof |
|---|---|
| Pods run in more than one zone | `kubectl get pods -n my-app -o wide`, compared with `kubectl get nodes -L topology.kubernetes.io/zone` |
| Pods with too many rights are refused | `kubectl run test -n my-app --image=busybox:1.38.0 -- true` fails |
| The pipeline cannot do more than it must | `kubectl auth can-i --list -n my-app --as system:serviceaccount:my-app:deployer` |
| Few people can read the Secrets | `kubectl auth can-i get secrets -n my-app --as-group my-app-developers --as somebody` says no |
| No password is in the values | `helm get values my-app -n my-app` |
| The image has a fixed version | `kubectl get deployment my-app -n my-app -o jsonpath='{..image}'` |
| The network is closed | The test in step 7 times out |
| HTTPS works, and HTTP leads to it | `curl -sI http://app.example.com` and `curl -sI https://app.example.com` |
| The certificate renews itself | `kubectl get certificate -n gateways -o custom-columns=NAME:.metadata.name,RENEWAL:.status.renewalTime` |
| The autoscaler has numbers | `kubectl get hpa -n my-app` shows no `<unknown>` |
| It holds the expected load | A load test in staging, with `kubectl top pod -n my-app-staging` next to it |
| A bad version does no harm | `helm history my-app -n my-app-staging` shows a failed update and a rollback |
| A node can go | `kubectl drain` in step 12, without an error seen from outside |
| An alert reaches a person | The failure on purpose in step 8 |
| The backup can be restored | `velero restore get` shows a completed restore that is not older than three months |
| Somebody is responsible | The names, and what to do for each alert, are written down where the person on call finds them |

## What this guide does not decide for you

It leads to a solid setup for one application in one cluster. It does not replace an architect who knows your company.
Still open, and yours to decide:

- **RPO and RTO**, and whether a second region or a second cluster is needed. This guide survives the loss of a zone,
  and not of a region.
- **Compliance**: audit logs, retention, where data may be stored, four-eyes rules, penetration tests.
- **Protection of the public entrance**: a web application firewall, protection against overload attacks, limits for
  each client. Usually a service of your cloud in front of the Gateway.
- **Trust in images**: signatures, and a rule in the cluster that admits only signed images from your registry.
- **Encryption between pods**, for example with a service mesh.
- **Many teams or clusters**: templates for namespaces, policies for all of them, GitOps, costs for each team.
- **The database**: its size, copies, updates and restore.
- **How the cluster itself is created**: best as code too, for example with Terraform or OpenTofu.

What was tested, and how: [Tests](../kubernetes.md#tests).
