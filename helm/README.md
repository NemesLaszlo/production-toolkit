# Helm

```text
helm/
├── README.md                 this file
├── examples/                 values files to start from: copy the one that is closest
│   ├── web-app/              a web application, reachable from outside
│   ├── web-app-with-storage/ one copy with a disk of its own
│   ├── queue-worker/         runs all the time, listens on no port
│   ├── scheduled-job/        runs at set times
│   └── production/           one file for all environments, one for staging, one for production
└── service/                  the chart
    ├── Chart.yaml            name and version
    ├── values.yaml           every setting, explained
    ├── values.schema.json    refuses unknown keys and wrong types
    └── templates/            the Kubernetes objects, see below
```

| You want to | Read |
|---|---|
| Install, update, use secrets and storage, solve a problem | [Kubernetes guide](../docs/kubernetes.md) |
| Set up production, step by step | [Production on Kubernetes](../docs/production/kubernetes.md) |
| Prepare a namespace, a Gateway or alerts | [`kubernetes/`](../kubernetes) |

## What the templates create

Each file creates one object, and starts with a comment that says what it is for.

| File in `service/templates/` | Object | Created when | Section in `values.yaml` |
|---|---|---|---|
| **`workload/`** | *What runs* | | |
| `workload/deployment.yaml` | Deployment | `schedule` is empty | 1 |
| `workload/cronjob.yaml` | CronJob | `schedule` is set | 1 |
| `workload/_pod.tpl` | The pod that both of them start | | 1, 2, 4, 5, 6 |
| **`config/`** | *Its settings* | | |
| `config/configmap.yaml` | ConfigMap | `configFiles` has a file | 2 |
| **`network/`** | *How others reach it* | | |
| `network/service.yaml` | Service | not for a job | 3 |
| `network/httproute.yaml` | HTTPRoute | `httpRoute.enabled` | 3 |
| `network/ingress.yaml` | Ingress | `ingress.enabled` | 3 |
| `network/networkpolicy.yaml` | NetworkPolicy | `networkPolicy.enabled` | 3 |
| **`availability/`** | *More than one copy* | | |
| `availability/hpa.yaml` | HorizontalPodAutoscaler | `autoscaling.enabled` | 4 |
| `availability/pdb.yaml` | PodDisruptionBudget | two or more replicas | 4 |
| **`storage/`** | *What survives a restart* | | |
| `storage/pvc.yaml` | PersistentVolumeClaim | `persistence.enabled` | 5 |
| **`access/`** | *Who it is* | | |
| `access/serviceaccount.yaml` | ServiceAccount | `serviceAccount.create` | 6 |
| **`tests/`** | | | |
| `tests/connection.yaml` | A pod that calls the Service | only during `helm test` | 7 |
| **Helpers** | *Create nothing* | | |
| `_names.tpl` | Names and labels that all files share | | |
| `_checks.tpl` | Refuses combinations that lose data or do nothing | | |
| `NOTES.txt` | The text that Helm prints after the installation | | |

The way of a request: HTTPRoute or Ingress → Service → pod. New to the chart? Read `values.yaml`, then
`workload/deployment.yaml` and `workload/_pod.tpl`.

## See the result without a cluster

```bash
helm template my-app helm/service -f helm/examples/web-app/values.yaml
```

The comments of the templates are in the output too.
