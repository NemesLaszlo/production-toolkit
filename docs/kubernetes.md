# Kubernetes

The chart in [`helm/service`](../helm/service) runs one application from one image: as a permanent service, or on a
schedule. It needs Kubernetes 1.30 or later and Helm 3 or 4.

A single server does not need Kubernetes. A Docker container run by systemd is easier to operate, and just as reliable
as a cluster with one node.

## Install

```bash
helm upgrade --install my-app helm/service --namespace my-app --create-namespace \
  --set image.repository=ghcr.io/me/my-app --set image.tag=1.2.3 --wait
helm test my-app --namespace my-app
```

For more than a few settings, write a values file, keep it in Git and pass it with `-f`:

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

[`values.yaml`](../helm/service/values.yaml) explains every setting. A key the chart does not know is refused, so
`replicaCount: 3` is an error and not a setting without effect.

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

With more than one environment, look at External Secrets or Sealed Secrets.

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
application adds its route.

**Ingress** (`ingress`) works with every controller. Do not start with ingress-nginx, the community controller that most
guides use: it was [retired in March 2026](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/) and gets no
security fixes any more. Traefik, HAProxy and the controllers of the cloud providers are maintained.

Upload limits and timeouts belong to the controller. When large uploads fail with the error 413, or long requests with
504, look for its annotations, not in the application.

## Why the defaults are what they are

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
| `CreateContainerConfigError`, "image will run as root" | Use an image with a user of its own. For nginx, for example, `nginxinc/nginx-unprivileged`. |
| `CreateContainerConfigError`, "non-numeric user" | The image names its user, and Kubernetes cannot tell whether that is root. Add `podSecurityContext.runAsUser` with the number, which `docker run --rm --entrypoint id <image>` prints. |
| "Read-only file system" in the log | Add the folder to `writablePaths`, or to `persistence` when its content must stay. |
| "Permission denied" on port 80 | Let the application listen on 8080. The Service still answers on port 80. |
| `OOMKilled` | Raise `resources.limits.memory`. |
| `ImagePullBackOff` | Check the tag. For a private registry, create a pull secret and name it in `imagePullSecrets`. |
| `Pending` with storage | `kubectl describe pvc my-app`. Often the cluster has no default storage class: set `persistence.storageClass`. |

`kubectl describe pod` shows the reason at the end, and `kubectl logs --previous` the last words of a container that
crashed.

## Tests

`tests/helm.sh` needs no cluster. It checks the rendered objects, that bad combinations are refused, and validates
everything against the Kubernetes and Gateway API schemas. `tests/helm-install.sh` installs the chart into a
[kind](https://kind.sigs.k8s.io) cluster with the restricted standard enforced, updates it, rolls it back and uninstalls
it.
