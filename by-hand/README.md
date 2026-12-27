# Files and scripts for the way by hand

For people who want to set up an application step by step, and see what each step does. No `service.conf`: you copy a file, change the lines
marked with `CHANGE`, and start it. Each script does one thing, checks everything before the first change, and says what it did.

| Folder | Guide |
|---|---|
| [`linux/`](linux) | [Linux service by hand](../docs/by-hand/linux.md): a systemd service, its update, a backup every night |
| [`docker/`](docker) | [Docker by hand](../docs/by-hand/docker.md): a Compose file, its update, backup and restore |
| [`kubernetes/`](kubernetes) | [Kubernetes by hand](../docs/by-hand/kubernetes.md): the settings for several copies with HTTPS. The chart is in [`helm/`](../helm), and what the cluster needs in [`kubernetes/`](../kubernetes) |
| [`windows/`](windows) | [IIS by hand](../docs/by-hand/iis.md) and [Windows service by hand](../docs/by-hand/windows-service.md) |

HTTPS: [nginx](../docs/by-hand/https.md) or [Apache](../docs/by-hand/https-apache.md) on Linux, and [IIS](../docs/by-hand/windows-service.md#https) on Windows.

The scripts end with 0 when it worked and with 2 when nothing was changed. 1 means that it did not work: an update has put the old version
back, and the others say what to do.
