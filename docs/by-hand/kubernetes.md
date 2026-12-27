# Kubernetes by hand

Your application runs in a cluster, in three copies or more, step by step. All files are ready: you change a few lines, start them with
`kubectl` and `helm`, and see what happens. About one hour, with a cluster that exists.

There is also a shorter way, in which `deploy.sh` checks everything first and does the steps 6 and 7 with one command:
[Kubernetes](../deploy/kubernetes.md).

**You need** a cluster with Kubernetes 1.35 or later in which you are an administrator, `kubectl` that is signed in to it,
[Helm](https://helm.sh/docs/intro/install/) 4, and a registry such as `ghcr.io`. The example is called `my-app`, listens on port 8080 in
the container, and people open it at `app.example.com`. On Windows, use Git Bash.

| Ready file | What it does | What you change | Step |
|---|---|---|---|
| [`docker/`](../../docker/README.md) | Builds the image, one folder for each language | The lines with `CHANGE` | 1 |
| [`namespace/`](../../kubernetes/namespace) | A room for the application, with limits, few rights and a closed network | Nothing | 2 |
| [`gateway/`](../../kubernetes/gateway) | HTTPS for the whole cluster, with a certificate that renews itself | Your host name | 4 |
| [`values.yaml`](../../by-hand/kubernetes/values.yaml) | Everything about your application | The lines with `CHANGE` | 5 |
| [`helm/service`](../../helm) | Makes the objects of Kubernetes out of `values.yaml` | Nothing | 6 |
| [`alerts.yaml`](../../kubernetes/monitoring/alerts.yaml) | Seven alerts | Nothing, or the name when it is not `my-app` | 8 |

**Is your application ready for several copies?** Each request of a user can reach another one. So files, sessions and jobs must not
live in one copy: [What the application needs](../production/several-servers.md#2-is-the-application-ready).

## 1 Build the image

On your computer, get the toolkit, copy the [Dockerfile for your language](../../docker/README.md) next to your code, and change the lines
marked with `CHANGE`. Then build, check and publish it:

```text
git clone https://github.com/NemesLaszlo/production-toolkit.git
cd production-toolkit
cp docker/node/{Dockerfile,.dockerignore} ~/my-app/
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app
docker login ghcr.io
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app --scan --push --first-push
```

What each of these does: [Docker image](../deploy/docker-image.md#2-copy-the-dockerfile-into-your-application), steps 2 to 4. All commands
below are run in the folder `production-toolkit`.

## 2 Create the namespace

First look where you are. Is it the right cluster?

```bash
kubectl config current-context
kubectl get nodes
```

Then create the room for your application. In it, no container runs as root, nobody may connect unless a rule says so, and a mistake
cannot use up the whole cluster:

```bash
kubectl apply -k kubernetes/namespace
```

Your application has another name, such as `shop`? Change the line `namespace:` in `kubernetes/namespace/kustomization.yaml`, and write
`shop` in the place of `my-app` in every command, in `values.yaml`, and in `kubernetes/monitoring/alerts.yaml`.

## 3 Create the passwords

They come from a file on your computer that is never in Git:

```bash
touch ~/my-app.env
chmod 600 ~/my-app.env
```

Open it, and write one `NAME=value` in each line, without quotes. Then bring it into the cluster:

```bash
kubectl create secret generic my-app -n my-app --from-env-file="$HOME/my-app.env" --dry-run=client -o yaml | kubectl apply --server-side -f -
```

For a private registry, one more, with a token that may only read. Then remove the `#` in front of `imagePullSecrets` in step 5:

```text
read -rs TOKEN
kubectl create secret docker-registry registry -n my-app --docker-server=ghcr.io --docker-username=me --docker-password="$TOKEN"
```

## 4 Set up HTTPS for the cluster

Once for each cluster. Is there a Gateway already? `kubectl get gateway -A` lists them: write its name into `values.yaml`, and go on with
step 5.

Install Envoy Gateway, which takes the requests, and cert-manager, which gets the certificates. In this order:

```bash
helm upgrade --install envoy-gateway oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 \
  --namespace envoy-gateway-system --create-namespace --wait
helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.22.0 \
  --namespace cert-manager --create-namespace --wait \
  --set crds.enabled=true --set config.gatewayAPI.enabled=true
```

Write your name in the place of `app.example.com` in [`gateway.yaml`](../../kubernetes/gateway/gateway.yaml). Then:

```bash
kubectl apply -k kubernetes/gateway
kubectl get gateway public -n gateways          # the column ADDRESS has the address of the load balancer
```

Point your DNS name at this address. After some minutes, `kubectl get certificate -n gateways` says `True`. This first certificate is for
tests, and browsers warn about it. When it is there, write `letsencrypt-production` in the place of `letsencrypt-staging` in
`gateway.yaml`, and apply the folder again.

Let's Encrypt has to reach your name from the internet. For a name that only your company knows:
[Gateway and certificate](../production/kubernetes.md#4-gateway-and-certificate).

## 5 Copy the settings, and change them

```bash
mkdir -p ~/my-app
cp by-hand/kubernetes/values.yaml ~/my-app/
```

Open `~/my-app/values.yaml`, and change the lines with `CHANGE`:

| Setting | What to write |
|---|---|
| `image` | Your image, and its version |
| `containerPort` | The port on which your application listens. It has to listen on `0.0.0.0`, not on `localhost` |
| `readinessPath`, `livenessPath` | An address that answers with 200 and needs no login |
| `env` | Your settings, but no passwords |
| `hostnames` | The name that people type into the browser, the same as in step 4 |
| `resources` | What one copy needs. The numbers in the file are a good start for a web application |
| `egress` | The address and the port of your database. What is not in this list is blocked |

The rest is ready for production, and can stay:

- **Three copies, and up to ten** when there is much to do, on different nodes when the cluster has them.
- **Updates without a gap.** A new copy starts first, and an old one goes only when the new one is ready.
- **Few rights.** No root, no writing outside of `/tmp`, no access to the cluster.

Keep this file in the Git repository of your application. It has no passwords in it.

## 6 Check, then start it

Helm makes the objects of Kubernetes out of your settings. The first command shows them to the cluster, which checks them and saves nothing:

```bash
helm template my-app helm/service -n my-app -f ~/my-app/values.yaml --skip-tests | kubectl apply -n my-app --dry-run=server -f -
```

Each line of the answer names one object and ends with `(server dry run)`. An error says which setting is wrong. Then start it. Helm waits until the copies are ready. When they do not get ready within five minutes, it takes everything back:

```bash
helm upgrade --install my-app helm/service -n my-app -f ~/my-app/values.yaml --rollback-on-failure --wait --timeout 5m
```

With Helm 3, write `--atomic` in the place of `--rollback-on-failure`.

**It worked when** the test succeeds, and after a moment three copies are `1/1` and `Running`:

```bash
helm test my-app -n my-app
kubectl get pods -n my-app
```

Then open `https://app.example.com`. Its log: `kubectl logs -n my-app deployment/my-app --all-pods --follow`.

**What is what?** Helm has made these objects out of `values.yaml`. A request goes from the Gateway to the HTTPRoute, to the Service, and to one
of the pods:

| Object | What it is for | Setting in `values.yaml` |
|---|---|---|
| Pod | One running copy of your application | `image`, `env`, `resources`, `probes` |
| Deployment | Keeps the copies running, and replaces them one after the other in an update | |
| HorizontalPodAutoscaler | Decides how many copies run | `autoscaling` |
| Service | One fixed address in the cluster for all copies | `containerPort` |
| HTTPRoute | Sends the requests for your name to the Service | `httpRoute` |
| NetworkPolicy | Who may connect to the copies, and where they may connect to | `networkPolicy` |
| PodDisruptionBudget | When a node is emptied for its update, only one copy at a time has to go | |
| ServiceAccount | The identity of the copies. It has no rights in the cluster | |
| Secret | The passwords from step 3. Helm does not create it, it only uses it | `envFromSecrets` |

![Users reach the Gateway, the HTTPRoute leads to the Service and the Service to the pods. The chart also creates the objects around them](../diagrams/kubernetes.png)

To see them as Kubernetes gets them, with a comment on every part: `helm template my-app helm/service -f ~/my-app/values.yaml`.

## 7 Update, and go back

Build and publish the next version as in step 1, without `--first-push`. Write its number into the line `tag:` in `values.yaml`, and run
the same command as in step 6:

```bash
helm upgrade --install my-app helm/service -n my-app -f ~/my-app/values.yaml --rollback-on-failure --wait --timeout 5m
```

A version that does not get ready replaces nothing: the old copies keep working all the time, and Helm goes back to them. The command then
ends with an error. What ran when, and what went wrong:

```bash
helm history my-app -n my-app
kubectl get events -n my-app --sort-by=.lastTimestamp | tail -n 15
```

**A changed password** needs a restart, because the application reads it only at its start. Change `~/my-app.env`, run the last command of step 3
again, and then this one. It replaces one copy after the other:

```bash
kubectl rollout restart -n my-app deployment/my-app
```

**To go back later**, write the old number into `values.yaml`, and run the first command of this step again. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

## 8 Make it ready for production

| Step | Guide |
|---|---|
| Alerts when it is down. [`alerts.yaml`](../../kubernetes/monitoring/alerts.yaml) is ready to use for the name `my-app` | [Monitoring and logs](../production/kubernetes.md#8-monitoring-and-logs) |
| A backup of the database, restored once | [Backup and restore](../production/kubernetes.md#9-backup-and-restore) |
| Does the cluster enforce the network rules? Not every one does | [Check the network rules](../production/kubernetes.md#7-check-the-network-rules) |
| The number of copies follows the work: `kubectl get hpa -n my-app` shows a number under TARGETS, and not `<unknown>` | [metrics-server](https://github.com/kubernetes-sigs/metrics-server) |
| A second environment for tests, with the same settings | [Staging and production](../production/kubernetes.md#5-values-for-staging-and-production) |
| Updates from a pipeline, with an account that can do nothing else | [Update from a pipeline](../production/kubernetes.md#10-update-from-a-pipeline) |
| Passwords from the vault of your company | [Secrets](../production/kubernetes.md#3-secrets) |

**Files that have to stay** belong in a database or in the object storage of your cloud, because all copies need them. A disk in the cluster
usually belongs to one node, so the application could have only one copy, and every update would be a gap:
[an example with a disk](../../helm/examples/web-app-with-storage/values.yaml).

## 9 Remove it

```bash
helm uninstall my-app -n my-app --wait
```

The namespace and the passwords stay. `kubectl delete namespace my-app` removes them too, with every disk in it and its data. This cannot be
undone.

## When it does not start

Helm takes a failed first installation away again, with its pods. So look while it waits, in a second terminal: `kubectl get pods -n my-app` shows the
state, and `kubectl describe pod -n my-app NAME` the reason, in the last lines. Too late? The cluster remembers what happened for an hour:
`kubectl get events -n my-app --sort-by=.lastTimestamp`.

| You see | Do this |
|---|---|
| `ImagePullBackOff` | The version is not in the registry, or it is private: step 3 |
| `CreateContainerConfigError` | The Secret `my-app` is missing: step 3. Or the image runs as root: it needs a `USER` that is a number, such as `USER 1000`. The [Dockerfiles](../../docker/README.md) have one |
| `Running`, but `0/1` | `containerPort` or `readinessPath` is wrong, or the application listens on `localhost` only |
| `CrashLoopBackOff` | `kubectl logs -n my-app NAME --previous` shows why it ended. "Read-only file system": add the folder to `writablePaths` |
| The application cannot reach its database | Add it to `egress` |
| `no matches for kind "HTTPRoute"` | Step 4 is missing. Without a public address: `enabled: false` below `httpRoute` |
| 503 or 504 in the browser, although `helm test` succeeds | `allowFrom` does not name the namespace in which the proxies of your Gateway run |
| `exceeded quota` | Fewer copies or less memory, or a higher number in `kubernetes/namespace/quota.yaml` |

**What was not tested:** a test runs the commands of the steps 2 to 7 and 9 in a small cluster with one node, up to a request over HTTPS. It
cannot get a certificate from Let's Encrypt or the address of a load balancer, and uses no private registry.

More: [Problems](../kubernetes.md#problems). Why the settings are what they are: [Kubernetes](../kubernetes.md).
