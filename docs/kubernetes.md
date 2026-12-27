# Kubernetes

The chart in [`helm/service`](../helm/service) runs one application from one image: as a permanent service, or on a
schedule. It needs Helm 3 or 4 and **Kubernetes 1.35 or later**. The chart still installs on 1.34, but that version has
had no security fixes since the end of October 2026: [update such a cluster](https://kubernetes.io/releases/).

| Where | What |
|---|---|
| [Deploy your app](deploy/kubernetes.md) | From an image to a running application, with one command |
| This page | How to use the chart, and what to do when something does not work |
| [Production on Kubernetes](production/kubernetes.md) | From an empty cluster to production, step by step |
| [`helm/`](../helm) | What each file of the chart creates, and [examples](../helm/examples) to start from |
| [`kubernetes/`](../kubernetes) | What the cluster needs around the chart: namespace, Gateway, alerts |

A single server does not need Kubernetes. A Docker container run by systemd is easier to operate, and just as reliable
as a cluster with one node.

![Users reach the Gateway, the HTTPRoute leads to the Service and the Service to the pods. The chart also creates the objects around them](diagrams/kubernetes.png)

## Install

[`kubernetes/deploy.sh`](../kubernetes/README.md#install-and-update-with-one-command) installs, updates and goes back with one
command, and checks everything before. [Kubernetes, step by step](deploy/kubernetes.md) shows it. With Helm alone:

```bash
helm upgrade --install my-app helm/service --namespace my-app --create-namespace \
  --set image.repository=ghcr.io/me/my-app --set image.tag=1.2.3 --wait
helm test my-app --namespace my-app
```

For more than a few settings, write a values file, keep it in Git and pass it with `-f`. The
[examples](../helm/examples) have one for a web application, one with storage, a worker, a job, and staging next to
production:

```yaml
image:
  repository: ghcr.io/me/my-app
  tag: "1.2.3"
replicas: 2
probes:
  readinessPath: /health/ready
  livenessPath: /health/live
configFiles:
  /app/appsettings.json: |
    { "Logging": { "LogLevel": { "Default": "Information" } } }
envFromSecrets: [my-app]
httpRoute:
  enabled: true
  parentRefs: [{ name: public, namespace: gateways }]
  hostnames: [app.example.com]
```

[`values.yaml`](../helm/service/values.yaml) explains every setting, in seven numbered sections. A key the chart does
not know is refused, so `replicaCount: 3` is an error and not a setting without effect.

Update with the same command and a new `image.tag`. `helm rollback my-app` goes back to the release before.

## Secrets

The chart does not create Secrets. Values are stored in the release, where everybody who can read Secrets in the
namespace finds them with `helm get values`, and they tend to end up in Git. Create the Secret on its own and name it in
`envFromSecrets`:

```bash
kubectl create secret generic my-app --namespace my-app --from-env-file=my-app.env
```

Pods read such variables only when they start. After changing the Secret:
`kubectl rollout restart deployment/my-app --namespace my-app`.

With more than one environment, take them from a vault: [Secrets](production/kubernetes.md#3-secrets).

## Run on a schedule

```yaml
schedule: "0 3 * * *"
job:
  timeZone: Europe/Budapest
```

The chart then creates a CronJob. A run that is due while the last one still works is skipped, and one that takes longer
than an hour is stopped (`job.activeDeadlineSeconds`). A failed run is not repeated: raise `job.backoffLimit` when the
job can safely run twice. Start it at once with
`kubectl create job --from=cronjob/my-app my-app-manual`.

## Storage

`persistence.enabled: true` mounts a volume at `/data`. Before you switch it on:

- The usual volume (`ReadWriteOnce`) belongs to one node at a time. The chart refuses more than one replica with it, and
  an update stops the old pod before it starts the new one. That is a short gap at every update.
- For several replicas, keep the data outside: a managed database, object storage. `ReadWriteMany` needs special storage
  and is a poor place for a database file.
- `helm uninstall` keeps the volume claim, and an installation with the same name uses it again. Deleting the claim, or
  the namespace, deletes the data, unless the storage class says `Retain`.

## Reach it from outside

Use one of these, or keep the Service internal.

**Gateway API** (`httpRoute`) is the successor of Ingress. Somebody runs a Gateway with the certificate, and each
application adds its route. [`kubernetes/gateway`](../kubernetes/gateway) has one with HTTPS.

**Ingress** (`ingress`) works with every controller. Do not start with ingress-nginx, the community controller that most
guides use: it was [retired in March 2026](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/) and gets no
security fixes any more. Traefik, HAProxy and the controllers of the cloud providers are maintained.

Upload limits and timeouts belong to the controller. When large uploads fail with the error 413, or long requests with
504, look for its annotations, not in the application.

## Why the defaults are what they are

The settings for security, with their reasons, are in [Hardening](hardening.md#kubernetes).

| Default | Reason |
|---|---|
| Not root, no capabilities, read-only file system | A break-in through the application gets as little as possible. It meets the "restricted" Pod Security Standard, so the chart also installs where that is enforced. |
| No token for the Kubernetes API | Few applications use it, and an attacker would. |
| A fixed `image.tag` is required | With `latest`, two pods can run different versions, and a rollback changes nothing. |
| Memory limit, but no CPU limit | Too much memory endangers the other pods on the node. A CPU limit slows the application down even when the CPU is idle. |
| The liveness probe only checks the port | A liveness probe that asks the database restarts every pod when the database is down. Put such checks into `readinessPath`. |
| 5 seconds wait before the stop | Requests still arrive for a moment while Kubernetes takes the pod out of the Service. Without the wait, some of them fail at every update. |
| `enableServiceLinks: false` | A Service called `redis` would add `REDIS_PORT=tcp://...` to every pod in the namespace, and break an application that reads `REDIS_PORT`. |
| Changed `configFiles` restart the pods | A file that is mounted by its path is not updated in a running pod. |
| Disruption budget only from two replicas on | It makes a node update stop one pod at a time. |

## Problems

| What you see | What to do |
|---|---|
| `CreateContainerConfigError`, "image will run as root" | Use an image with a user of its own. For nginx, for example, `nginx/nginx-unprivileged`. |
| `CreateContainerConfigError`, "non-numeric user" | The image names its user, and Kubernetes cannot tell whether that is root. Add `podSecurityContext.runAsUser` with the number, which `docker run --rm --entrypoint id <image>` prints. |
| "Read-only file system" in the log | Add the folder to `writablePaths`, or to `persistence` when its content must stay. |
| "Permission denied" on port 80 | Let the application listen on 8080. The Service still answers on port 80. |
| `OOMKilled` | Raise `resources.limits.memory`. |
| `ImagePullBackOff` | Check the tag. For a private registry, create a pull secret and name it in `imagePullSecrets`. |
| No pods at all | `kubectl get events -n my-app`. Often the quota of the namespace is used up. |
| Works with `helm test`, but not from outside (503, 504) | `networkPolicy.allowFrom` must name the namespace in which the proxies of the Gateway run. |
| The application cannot reach its database | In a closed namespace, or with `restrictEgress`, list the database in `networkPolicy.egress`. |
| `Pending` with storage | `kubectl describe pvc my-app`. Often the cluster has no default storage class: set `persistence.storageClass`. |

`kubectl describe pod` shows the reason at the end, and `kubectl logs --previous` the last words of a container that
crashed.

## Tests

`tests/kubernetes-deploy.sh` checks what `deploy.sh` refuses and prints, without a cluster. `tests/helm.sh` needs no cluster. It checks the rendered objects, that bad combinations are refused, and that the alerts
fire. It validates the chart, all examples and `kubernetes/` against the schemas of Kubernetes 1.34 and 1.38, the
Gateway API, cert-manager, External Secrets and the Prometheus Operator.

`tests/helm-install.sh` needs a [kind](https://kind.sigs.k8s.io) cluster. It applies `kubernetes/namespace`, installs
the chart there with the rights of the deployer, updates it, rolls it back and uninstalls it. It also checks that the
closed network is closed. Then `deploy.sh` does the same: install, update, a version that does not come up, back, uninstall.

`tests/by-hand-kubernetes.sh` follows [Deploy to Kubernetes](by-hand/kubernetes.md) in a kind cluster, with the commands of the page: the Gateway, three
copies, an update during which it asks all the time, a version that does not start, and the removal.

By hand, in kind with Kubernetes 1.37 and Calico: the commands of the steps 2, 4, 6, 7, 8, 10 and 11 of the production
guide, with a certificate that signs itself, and a small Prometheus. **Not tested**, because it needs a cloud, a public
name or several nodes: load balancers, Let's Encrypt, a vault, Velero, draining a node, and the cloud settings in the
comments. These come from the current documentation of each product.
