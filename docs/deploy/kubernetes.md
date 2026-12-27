# Kubernetes

Your image runs in a cluster, in several copies. One command checks everything first, waits until the new version works, and
brings the old one back when it does not. About 30 minutes, with a cluster that exists.

To do and see each step yourself, with `helm` and ready files: [step by step](../by-hand/kubernetes.md).

A **cluster** is a group of servers, its nodes, which run your application together. A **pod** is one running copy of it. **Helm** makes the objects
that Kubernetes needs out of one file with your settings, `values.yaml`, and a set of templates, the **chart**. [More words, and each
object](../by-hand/kubernetes.md).

**You need** an application that is [prepared for a server](../prepare-app.md), a cluster with Kubernetes 1.35 or later, `kubectl` that is signed in
to it, `helm` 3 or 4, and an image in a registry: [Docker image](docker-image.md), steps 1 to 4. On Windows, run the script in Git Bash. For one
server, [Docker without Kubernetes](docker-image.md#5-run-it-on-a-server) is less work.

The example is called `my-app` and listens on port 8080. All commands are run from the folder of the toolkit, on your computer.

![Users reach the Gateway, the HTTPRoute leads to the Service and the Service to the pods. The chart also creates the objects around them](../diagrams/kubernetes.png)

## 1 Look where you are

```bash
kubectl config current-context
kubectl get nodes
```

Is it the right cluster? `deploy.sh` shows it before each change and asks. With more than one cluster, add `--context NAME` to
each command.

## 2 Create the namespace

A room for one application, with limits, a closed network, and an account for the pipeline that can do nothing outside of it. You
have to be an administrator of the cluster:

```bash
kubectl apply -k kubernetes/namespace
```

It is called `my-app`. For another name, change the line `namespace:` in `kubernetes/namespace/kustomization.yaml`.
[What each file does](../../kubernetes/README.md)

## 3 Create the passwords

Write them into a file that is not in Git, one `NAME=value` in each line. Your application has no passwords? Leave the file empty: the pods do not start
without the Secret, the object that this command creates.

```bash
kubectl create secret generic my-app -n my-app --from-env-file=my-app.env
```

For a private registry, one more, with a token that may only read. The token is not in the command, so that it does not stay in
the history of your shell:

```bash
read -rs TOKEN
kubectl create secret docker-registry registry -n my-app --docker-server=ghcr.io --docker-username=me --docker-password="$TOKEN"
```

## 4 Write the settings

Save this as `values.yaml`, in the repository of your application:

```yaml
image:
  repository: ghcr.io/me/my-app
replicas: 2
containerPort: 8080
probes:
  readinessPath: /health              # may ask the database: /health/ready, when you have two addresses
  livenessPath: /health               # must not: it restarts the application when it fails
env:
  - name: LOG_LEVEL
    value: info
envFromSecrets: [my-app]
# imagePullSecrets: [registry]        # for a private registry
resources:
  requests: { cpu: 100m, memory: 256Mi }
  limits: { memory: 512Mi }
networkPolicy:
  enabled: true                       # the namespace is closed, this opens what the application needs
  restrictEgress: true
  egress: []                          # its database, for example:
  # - to: [{ ipBlock: { cidr: 10.0.0.0/16 } }]
  #   ports: [{ protocol: TCP, port: 5432 }]
```

The version is not in it: it comes with the command. [Why two addresses](../prepare-app.md#start-with-one-address-then-add-a-second), and
[how often Kubernetes asks them](../by-hand/kubernetes.md#in-detail-how-a-copy-is-watched-and-stopped). All settings, with what they do:
[`values.yaml` of the chart](../../helm/service/values.yaml). Complete ones, also with storage, for a worker and for a job:
[examples](../../helm/examples).

## 5 Check, then install

```bash
./kubernetes/deploy.sh check my-app 1.0.0 -f values.yaml
```

```text
my-app 1.0.0 in the cluster production, namespace my-app
  ok   The cluster answers, with Kubernetes v1.37.0
  ok   The namespace my-app exists, with the Pod Security Standard "restricted"
  ok   my-app is not installed yet
  ok   The settings fit to the chart. It will run ghcr.io/me/my-app:1.0.0
  ok   What the pods need is there: Secret my-app
  ok   The cluster accepts all objects. It has checked them and saved nothing

Nothing to fix.
```

Each `FIX` says what to do. Nothing has changed yet. Then:

```bash
./kubernetes/deploy.sh install my-app 1.0.0 -f values.yaml
```

**It worked when** `./kubernetes/deploy.sh status my-app` says `All copies work.` To see it in your browser at
http://localhost:8080, before it has a public address:

```bash
kubectl port-forward -n my-app service/my-app 8080:80
```

## 6 Make it public

The usual way is the Gateway API: one entrance with the certificate for the whole cluster, and each application adds its name.
Setting up the entrance is [step 4 of the production guide](../production/kubernetes.md#4-gateway-and-certificate). Then add this to
`values.yaml`:

```yaml
httpRoute:
  enabled: true
  parentRefs: [{ name: public, namespace: gateways }]
  hostnames: [app.example.com]
```

Also let only the Gateway connect to your application. Without `allowFrom`, everything in the cluster may connect to its port. Envoy Gateway runs its
proxies in the namespace `envoy-gateway-system`. With another Gateway, ask which namespace it uses: a wrong name gives the error 503 or 504 in the
browser. Add `allowFrom` to the block `networkPolicy` that is already in the file:

```yaml
networkPolicy:
  allowFrom:
    - namespaceSelector:
        matchLabels: { kubernetes.io/metadata.name: envoy-gateway-system }
```

Then run the `install` command of step 5 again. A complete file: [the example for production](../../helm/examples/production/common.yaml).

## 7 Update, and go back

```bash
./kubernetes/deploy.sh update my-app 1.1.0                    # with the settings it has
./kubernetes/deploy.sh update my-app 1.1.0 -f values.yaml     # with changed settings
```

`update` is for an application that is installed already. The first time, and in a pipeline that may be the first, use `install`: it
updates too.

When the new version does not get ready, the old one runs again, and you see the reason:

```text
ERROR: my-app 1.1.0 did not come up.
  The image cannot be downloaded. Does the version exist in the registry? A private one needs imagePullSecrets.
The version before runs again: 1.0.0 (revision 3)
```

To go back later, and to see what ran when:

```bash
./kubernetes/deploy.sh history my-app
./kubernetes/deploy.sh back my-app             # to the last version that worked
./kubernetes/deploy.sh back my-app 3           # to a certain revision from the history
```

`back` passes over versions that were taken back before. It names the version that it takes, and how to choose another one.

The data does not go back with it: [What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

In a pipeline, add `--yes`. The exit code is 0 when it works, 1 when it failed after the change had begun, and 2 when
nothing was changed. The account for
it, and a workflow to copy: [Update from a pipeline](../production/kubernetes.md#10-update-from-a-pipeline).

## 8 Make it ready for production

| Step | Guide |
|---|---|
| Staging with the same settings, and only the differences in a file of its own | [Values](../production/kubernetes.md#5-values-for-staging-and-production) |
| Passwords from the vault of your company | [Secrets](../production/kubernetes.md#3-secrets) |
| Does the cluster enforce the network rules? Not every one does | [Check the network rules](../production/kubernetes.md#7-check-the-network-rules) |
| A message when it is down, and the logs in one place | [Monitoring and logs](../production/kubernetes.md#8-monitoring-and-logs) |
| A backup, restored once | [Backup and restore](../production/kubernetes.md#9-backup-and-restore) |

The whole list: [Before the first users](../production/kubernetes.md#13-before-the-first-users).

## Without the script

`deploy.sh` only calls `helm` and `kubectl`. The same by hand, after the steps 1 to 4:

```bash
helm upgrade --install my-app helm/service --namespace my-app -f values.yaml --set image.tag=1.0.0 \
  --rollback-on-failure --wait --timeout 5m          # Helm 3: --atomic in the place of --rollback-on-failure
helm test my-app --namespace my-app                  # does it answer?
helm history my-app --namespace my-app
helm rollback my-app 3 --namespace my-app --wait     # 3: a revision from the history that worked
helm uninstall my-app --namespace my-app             # volumes stay
```

**With nothing but `kubectl` against the cluster:** let Helm write plain YAML, read it, and keep it in Git:

```bash
helm template my-app helm/service --namespace my-app -f values.yaml --set image.tag=1.0.0 \
  --no-hooks --kube-version 1.37 > my-app.yaml       # the version of your cluster
kubectl diff -n my-app -f my-app.yaml                # what would change
kubectl apply -n my-app -f my-app.yaml
kubectl rollout status -n my-app deployment/my-app --timeout 5m || kubectl rollout undo -n my-app deployment/my-app
```

`undo` brings back the old image and its variables, not a changed Service or ConfigMap. For those, apply the file of the old version from Git.

## When it does not start

`deploy.sh` prints the reason, the events and the last log lines. Later, `./kubernetes/deploy.sh logs my-app` shows them.

| You see | Do this |
|---|---|
| `There is no namespace my-app` | Step 2, or the wrong cluster |
| "image will run as root", "non-numeric user" | The image needs `USER 1000`, a number. `./docker/check.sh IMAGE:VERSION` finds this before |
| "Read-only file system" in the log | Name the folder, next to `/tmp`: `writablePaths: [/tmp, /run]`. For files that must stay, `persistence` |
| `The application runs, but does not get ready` | `containerPort` and `readinessPath` have to be those of the application, and it has to [listen on `0.0.0.0`](../prepare-app.md#3-it-listens-where-you-tell-it-to) |
| The application cannot reach its database | The network is closed. Add the database to `networkPolicy.egress` |
| `There is no my-app in the namespace ..., so there is nothing to update` | The first time, use `install` with `-f values.yaml` |
| `This would delete the volume claim my-app, with its data` | Run the command that it prints first. It tells the cluster to keep the volume |
| `This creates the volume claim my-app, and would delete it with its data ...` | Set `persistence.keepOnUninstall: true`, which is the default |
| `Another update is running, or one was killed` | When none is running, run the command that it prints |
| `the pod of helm test could not start` | The cluster cannot download the image in `test.image`, or does not allow it. The application is not the cause |
| `The namespace may not use more` | Fewer copies or less memory, or a higher number in `kubernetes/namespace/quota.yaml` |

More: [Problems](../kubernetes.md#problems). How the chart works, and why its defaults are what they are:
[Kubernetes](../kubernetes.md).
