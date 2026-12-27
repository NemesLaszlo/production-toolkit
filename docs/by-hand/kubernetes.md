# Deploy to Kubernetes

Your application runs in a cluster, in three copies or more, step by step. All files are ready: you change a few lines, start them with
`kubectl` and `helm`, and see what happens. The steps 1 to 7 bring it into the cluster, and 8 to 10 make it ready for its users. About two hours,
with a cluster that exists.

**Some words first.** A **cluster** is a group of servers, and each of them is a **node**. You tell the cluster what should run, and it decides on
which node. A **pod** is one running copy of your application. A **namespace** is a separate area for one application. The **Gateway** takes the
requests from the internet and passes them on. `kubectl` is the command that talks to the cluster. **Helm** makes all objects that Kubernetes needs
out of one short file with your settings, `values.yaml`. The templates for this are called a **chart**, and the one of this toolkit is in
`helm/service`.

There is also a shorter way, in which `deploy.sh` checks everything first and does the steps 6 and 7 with one command:
[Kubernetes with one command](../deploy/kubernetes.md).

**You need** an application that is [prepared for a server](../prepare-app.md), a cluster with Kubernetes 1.35 or later in which you are an
administrator, `kubectl` that is signed in to it, [Helm](https://helm.sh/docs/intro/install/) 4, and a registry such as `ghcr.io`. The example is
called `my-app`, listens on port 8080 in the container, and people open it at `app.example.com`. On Windows, use Git Bash.

| Ready file | What it does | What you change | Step |
|---|---|---|---|
| [`docker/`](../../docker/README.md) | Builds the image, one folder for each language | The lines with `CHANGE` | 1 |
| [`namespace/`](../../kubernetes/namespace) | A room for the application, with limits, few rights and a closed network | Nothing | 2 |
| [`gateway/`](../../kubernetes/gateway) | HTTPS for the whole cluster, with a certificate that renews itself | Your host name | 4 |
| [`values.yaml`](../../by-hand/kubernetes/values.yaml) | Everything about your application | The lines with `CHANGE` | 5 |
| [`helm/service`](../../helm) | Makes the objects of Kubernetes out of `values.yaml` | Nothing | 6 |
| [`monitoring.yaml`](../../by-hand/kubernetes/monitoring.yaml) | Sends a mail when something is down | The lines with `CHANGE` | 8 |
| [`alerts.yaml`](../../kubernetes/monitoring/alerts.yaml) | Seven alerts | Nothing, or the name when it is not `my-app`. With a Prometheus of your company, the label | 8 |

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

Three things in these commands are examples:

- **`docker/node`** is for Node.js. Take `docker/dotnet`, `docker/python`, `docker/java` or `docker/static` for yours.
- **`ghcr.io/me/my-app`** is the name of your image. `ghcr.io` is the registry of GitHub, and `me` is your user name there, in lower case.
- **`docker login`** asks for your user name and a password. GitHub wants a token in the place of the password: create a "personal access token
  (classic)" with the right `write:packages` in the settings of your account.

The Dockerfiles expect that your application [listens on port 8080](../prepare-app.md#3-it-listens-where-you-tell-it-to), and that it answers at
[`/health`](../prepare-app.md#1-an-address-that-says-whether-it-works). In a container it has to listen
on `0.0.0.0`, and the data belongs into `/data`. The Dockerfiles set `HOST` (Node.js, Java) and `DATA_FOLDER` for this, and the examples of that page read them.

It needs a setting to start, such as `DATABASE_URL`? Set the variable in your terminal, and add `--env DATABASE_URL` to the commands with `build.sh`,
which start the image to check it.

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

Open it, and write one `NAME=value` in each line, without quotes, for example `DATABASE_URL=...`. Your application has no passwords? Leave it empty,
but do this step: the copies do not start without the Secret. A **Secret** is the object in which Kubernetes keeps passwords. Bring the file into the
cluster:

```bash
kubectl create secret generic my-app -n my-app --from-env-file="$HOME/my-app.env" --dry-run=client -o yaml | kubectl apply --server-side -f -
```

For a private registry, one more, with a token that may only read. Then remove the `#` in front of `imagePullSecrets` in step 5:

```text
read -rs TOKEN
kubectl create secret docker-registry registry -n my-app --docker-server=ghcr.io --docker-username=me --docker-password="$TOKEN"
```

## 4 Set up HTTPS for the cluster

Once for each cluster. Is there a Gateway already? `kubectl get gateway -A` lists them. Then install nothing here. Note its name and its namespace,
and go on with step 5. When you have copied `values.yaml` there, write both into the line `parentRefs`, and the namespace in which its proxies run
into `allowFrom`. Ask whoever looks after the cluster for that one, and whether the Gateway accepts your host name.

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
| `containerPort` | The port on which your application listens. It has to [listen on `0.0.0.0`](../prepare-app.md#3-it-listens-where-you-tell-it-to), not on `localhost` |
| `readinessPath` | An address that says whether this copy can work for a user now. It may ask the database: `/health/ready`, when you have [two addresses](../prepare-app.md#start-with-one-address-then-add-a-second) |
| `livenessPath` | An address that only says whether the program is alive: `/health`. It must not ask the database. Without an answer, Kubernetes starts the copy again |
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

### In detail: how a copy is watched and stopped

Kubernetes asks the two addresses again and again. These questions are called **probes**:

| Probe | It asks | How often | Without a good answer |
|---|---|---|---|
| Startup | `livenessPath` | Every 2 seconds, for up to 120 seconds after the start | The container is started again. The other two begin after the first good answer |
| Readiness | `readinessPath` | Every 10 seconds | After three times, the Service sends no more requests to this copy. They come back with the next good answer |
| Liveness | `livenessPath` | Every 10 seconds | After three times, the container is started again |

An answer has 3 seconds, and a status code from 200 to 399 is a good one. A slow start needs a higher `probes.startupSeconds`.

**An update** starts one new copy before it stops an old one (`maxSurge: 1`, `maxUnavailable: 0`). The old copy waits 5 seconds, because requests
still arrive for a moment (`preStopSeconds`). Then it gets `SIGTERM`, and after 30 seconds in all it is ended by force
(`terminationGracePeriodSeconds`).

Why the chart does it like this: [Why the defaults are what they are](../kubernetes.md#why-the-defaults-are-what-they-are). All settings are in
[`helm/service/values.yaml`](../../helm/service/values.yaml).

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

## 8 Get a message when something is down

Prometheus collects the numbers of the cluster, and Alertmanager sends a mail when one of them is bad. Does your company have a monitoring already? Then
apply only `alerts.yaml`, the last line of the commands below, and go on. It has the label `release: monitoring`. Ask which label your
Prometheus looks for, and write that one in its place: without it, the alerts are ignored, and nobody tells you.

![Prometheus watches your application, and Alertmanager sends a mail to a person. It also calls a place outside of the cluster every five minutes, which complains when the calls stop. One more check asks the application from outside](../diagrams/kubernetes-alerts.png)

Copy the settings, and create a file for the password of the mail account that sends the messages:

```bash
cp by-hand/kubernetes/monitoring.yaml ~/my-app/
touch ~/alert-mail
chmod 600 ~/alert-mail
```

Write the password into `~/alert-mail`, and change the lines with `CHANGE` in `~/my-app/monitoring.yaml`: who gets the messages, the mail account, and an
address outside of the cluster that expects a call every five minutes. When the whole cluster is gone, nothing in it can send a mail. Then this
address notices that the calls have stopped. [healthchecks.io](https://healthchecks.io) has such addresses, and so does
[Uptime Kuma](https://github.com/louislam/uptime-kuma) with a "push" monitor.

```bash
kubectl create namespace monitoring
kubectl create secret generic alert-mail -n monitoring --from-file=password="$HOME/alert-mail"
helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack --version 96.9.5 \
  --namespace monitoring -f ~/my-app/monitoring.yaml --wait --timeout 10m
helm upgrade cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.22.0 \
  --namespace cert-manager --reuse-values --wait \
  --set prometheus.servicemonitor.enabled=true --set prometheus.servicemonitor.labels.release=monitoring
kubectl apply -f kubernetes/monitoring/alerts.yaml
```

The fourth command lets cert-manager report when a certificate ends. Leave it out when you have not installed cert-manager yourself in step 4. [What each alert means](../production/kubernetes.md#8-monitoring-and-logs)

**One check from outside** is still missing: let a service call `https://app.example.com/health` every minute. It sees what your users see.

**It worked when** the address outside of the cluster shows a call, and a failure on purpose reaches a person. This one disturbs nobody. It is an alert that
you send yourself, and the mail comes after about a minute:

```bash
kubectl exec -n monitoring alertmanager-monitoring-kube-prometheus-alertmanager-0 -c alertmanager -- \
  amtool alert add alertname=Test severity=critical namespace=my-app --annotation='summary="Only a test"' --alertmanager.url=http://127.0.0.1:9093
```

**Logs that stay.** `kubectl logs` shows only copies that still exist. The logging of your cloud collects the rest: switch it on for the cluster.

## 9 Is the network really closed?

A cluster accepts the rules for the network also when nothing enforces them, and does not say so. Only a try shows it. From another namespace, a
connection to your application has to fail:

```bash
kubectl run probe -n default --rm -i --restart=Never --image=busybox:1.38.0 -- wget -q -T 5 -O - http://my-app.my-app
```

**It worked when** this ends with `download timed out`. When it prints a page or an error of your application, the cluster does not enforce the rules:
its documentation names the setting.

## 10 Before the first users

A line without a proof is not done:

| Done when | Proof |
|---|---|
| The copies run on different nodes | `kubectl get pods -n my-app -o wide` |
| Their number follows the work | `kubectl get hpa -n my-app` shows a number under TARGETS, and not `<unknown>`. Otherwise the cluster needs the [metrics-server](https://github.com/kubernetes-sigs/metrics-server) |
| The network is closed | Step 9 |
| HTTPS works, and HTTP leads to it | `curl -sI http://app.example.com` and `curl -sI https://app.example.com`, without a warning about the certificate |
| The certificate renews itself | `kubectl get certificate -n gateways` says `True`, with `letsencrypt-production` from step 4 |
| A bad version does no harm | A version that does not exist: the command of step 7 ends with an error, and the application still answers |
| A node can go | `kubectl drain NODE --ignore-daemonsets --delete-emptydir-data` on one node, without an error seen from outside. Then `kubectl uncordon NODE` |
| The database can be restored | A restore into an empty database, not older than three months. Take a managed database that can go back to any minute |
| A message reaches a person | The test in step 8 |
| It holds the expected load | A load test, with `kubectl top pod -n my-app` next to it. Then correct `resources` |
| Somebody is responsible | The names, and what to do for each alert, are written down where the person on call finds them |

**Files that have to stay** belong in a database or in the object storage of your cloud, because all copies need them. A disk in the cluster
usually belongs to one node, so the application could have only one copy, and every update would be a gap:
[an example with a disk](../../helm/examples/web-app-with-storage/values.yaml), and [its backup](../production/kubernetes.md#9-backup-and-restore).

**For a team**, three more things pay off: [a second environment for tests](../production/kubernetes.md#5-values-for-staging-and-production),
[updates from a pipeline](../production/kubernetes.md#10-update-from-a-pipeline) with an account that can do nothing else, and
[passwords from a vault](../production/kubernetes.md#3-secrets).

## 11 Remove it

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
| `Running`, but `0/1` | `containerPort` or `readinessPath` is wrong, or the application [listens on `localhost` only](../prepare-app.md#3-it-listens-where-you-tell-it-to) |
| `CrashLoopBackOff` | `kubectl logs -n my-app NAME --previous` shows why it ended. "Read-only file system": add the folder to `writablePaths` |
| The application cannot reach its database | Add it to `egress` |
| `no matches for kind "HTTPRoute"` | Step 4 is missing. Without a public address: `enabled: false` below `httpRoute` |
| 503 or 504 in the browser, although `helm test` succeeds | `allowFrom` does not name the namespace in which the proxies of your Gateway run |
| `exceeded quota` | Fewer copies or less memory, or a higher number in `kubernetes/namespace/quota.yaml` |

**What was not tested:** a test runs the commands of the steps 2 to 9 and 11 in a small cluster with one node, up to a request over HTTPS and a
call of the monitoring. It cannot get a certificate from Let's Encrypt or the address of a load balancer, and it uses no private registry and no
mail server.

More: [Problems](../kubernetes.md#problems). Why the settings are what they are: [Kubernetes](../kubernetes.md).
