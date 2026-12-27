# Files and scripts for the way step by step

For people who want to set up an application step by step, and see what each step does. No `service.conf`: you copy a file, change the lines
marked with `CHANGE`, and start it. Each script does one thing, checks everything before the first change, and says what it did.

| Folder | Guide |
|---|---|
| [`linux/`](linux) | [Deploy on Linux](../docs/by-hand/linux.md): a systemd service, its update, a backup every night. `production-check.sh` shows what is missing for production, also for Docker: [Go live on Linux](../docs/by-hand/go-live-linux.md) |
| [`docker/`](docker) | [Deploy with Docker](../docs/by-hand/docker.md): a Compose file, its update, backup, restore, and a copy in another place |
| [`kubernetes/`](kubernetes) | [Deploy to Kubernetes](../docs/by-hand/kubernetes.md): the settings for several copies with HTTPS, and for the monitoring. The chart is in [`helm/`](../helm), and what the cluster needs in [`kubernetes/`](../kubernetes) |
| [`windows/`](windows) | [Deploy to IIS](../docs/by-hand/iis.md) and [Deploy on Windows](../docs/by-hand/windows-service.md). `production-check.ps1` shows what is missing for production: [Go live on Windows](../docs/by-hand/go-live-windows.md) |

HTTPS: [nginx](../docs/by-hand/https.md) or [Apache](../docs/by-hand/https-apache.md) on Linux, and [IIS](../docs/by-hand/windows-service.md#https) on Windows.

The scripts end with 0 when it worked and with 2 when nothing was changed. 1 means that it did not work: an update has put the old version
back, and the others say what to do.
