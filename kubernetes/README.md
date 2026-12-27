# Kubernetes: what the cluster needs around the chart

The chart in [`helm/service`](../helm) runs the application. These files prepare the place where it runs. They are plain
YAML, without templates, so that you can read them, change them and keep them in your own repository.

```text
kubernetes/
├── README.md             this file
├── deploy.sh             installs, updates and brings back your application
├── namespace/            a room for one application: rights, limits, closed network
├── secrets/              secrets from the vault of your company
├── gateway/              the entrance: HTTPS, certificate, redirect
└── monitoring/           alerts
```

Follow the [production guide](../docs/production/kubernetes.md) to use them in the right order. It also says how to see
that each step worked.

## Install and update with one command

`deploy.sh` does by name what the guide does step by step with `helm` and `kubectl`:

```bash
./kubernetes/deploy.sh check my-app 1.2.3 -f values.yaml       # every check, changes nothing
./kubernetes/deploy.sh install my-app 1.2.3 -f values.yaml
./kubernetes/deploy.sh update my-app 1.2.4                     # with the settings it has
./kubernetes/deploy.sh back my-app                             # to the last version that worked
```

Before a change, it asks the cluster whether the namespace, the Secrets and the Gateway exist, and whether it would accept the
objects. It shows which cluster it is, and asks you. When the new version does not come up, the old one runs again, and you see
the reason: the events and the last log lines. It never deletes a volume claim, and refuses what would do so. All commands:
`./kubernetes/deploy.sh help`.

It needs `kubectl`, Helm 3 or 4, and Bash 4.4 or later. Every Linux since 2018 has this Bash, and so has Git Bash on Windows. On
macOS: `brew install bash`.

## What the files create

| File | Object | What it is for | Change before |
|---|---|---|---|
| **`namespace/`** | | *Once for each application and environment* | |
| `kustomization.yaml` | | Applies the folder as one unit | The name of the namespace |
| `namespace.yaml` | Namespace | Refuses pods that want more rights than they need | |
| `quota.yaml` | ResourceQuota | The most it may use | The numbers |
| `limits.yaml` | LimitRange | Values for containers that name none | |
| `network.yaml` | NetworkPolicy | Closed, except for DNS and neighbours | |
| `deployer.yaml` | ServiceAccount, Role, RoleBinding | The pipeline may manage the kinds of objects that the chart creates, only in this namespace | |
| `readers.yaml` | RoleBinding | Developers may look and read logs | The name of the group |
| **`secrets/`** | | *Once for each application and environment* | |
| `external-secret.yaml` | SecretStore, ServiceAccount, ExternalSecret | Copies secrets from a vault | Everything: it is an example for AWS |
| **`gateway/`** | | *Once for each cluster* | |
| `kustomization.yaml` | | Applies the folder as one unit | |
| `namespace.yaml` | Namespace | For the Gateway and its certificates | |
| `gatewayclass.yaml` | GatewayClass | Chooses Envoy Gateway | Remove it when your cloud has a class |
| `issuer.yaml` | ClusterIssuer | Where certificates come from | |
| `gateway.yaml` | Gateway | The load balancer, HTTPS and who may use it | The host name |
| `redirect.yaml` | HTTPRoute | From HTTP to HTTPS | |
| **`monitoring/`** | | *Once for each application* | |
| `alerts.yaml` | PrometheusRule | Seven alerts that need somebody to act | The namespace |

## Who applies them

An administrator of the cluster. The account of the pipeline must not be able to change its own rights and limits, so its
role leaves them out. One exception: the chart creates network policies, and Kubernetes cannot exclude a single one, so the
account could also change `closed-by-default`.

## See the result without a cluster

```bash
kubectl kustomize kubernetes/namespace
```

And what would change in a cluster: `kubectl diff -k kubernetes/namespace`.

`tests/helm.sh` checks every file against the schemas of the oldest and the newest supported Kubernetes, and gives the
alerts numbers that must raise them. `tests/helm-install.sh` applies `namespace/` to a cluster and installs the chart in
it, with the rights of the deployer, by hand and with `deploy.sh`. `tests/kubernetes-deploy.sh` tests what `deploy.sh`
refuses, without a cluster.
