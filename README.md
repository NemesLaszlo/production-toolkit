# service-deployment-toolkit

**Turn a program, a Docker container or a Compose project into a reliable service, on Linux and Windows, with one small
file.**

[![CI](https://github.com/NemesLaszlo/service-deployment-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/NemesLaszlo/service-deployment-toolkit/actions/workflows/ci.yml)
[![CodeQL](https://github.com/NemesLaszlo/service-deployment-toolkit/actions/workflows/codeql.yml/badge.svg)](https://github.com/NemesLaszlo/service-deployment-toolkit/actions/workflows/codeql.yml)
[![Release](https://img.shields.io/github/v/release/NemesLaszlo/service-deployment-toolkit)](https://github.com/NemesLaszlo/service-deployment-toolkit/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Describe your application in a `service.conf`:

```ini
NAME=my-app
TYPE=docker
IMAGE=ghcr.io/me/my-app:1.2.3
PORT=127.0.0.1:8080:80
VOLUME=my-app-data:/data
HEALTH_URL=http://127.0.0.1:8080/health
```

and install it:

```bash
sudo ./linux/install.sh --config service.conf         # systemd
```

```powershell
.\windows\install.ps1 -Config service.conf            # Task Scheduler, or a Windows service
```

It now starts with the computer, comes back after a crash and writes its log to one place. To update, change the version
and run the same command. When the new version does not come up, the old one is put back.

## What you get

- **One file, no scripts to edit.** The same `service.conf` works on Linux and Windows.
- **Safe updates.** Everything that can fail is checked, and the new image downloaded, while the old version still runs.
- **Few rights.** Programs run in an account of their own or as `LOCAL SERVICE`, on Linux in the sandbox of systemd.
  Folders that other users can change are refused.
- **[Scheduled jobs](docs/scheduled-jobs.md)** with one more line: `SCHEDULE=daily 03:00`.
- **Your data stays.** Nothing here deletes data, and services and containers of others are never touched.
- **No dependencies.** Bash or PowerShell 5.1, which are already there.
- **The next steps, ready to use:** [nginx and Apache](docs/reverse-proxy.md) with HTTPS in front of the application,
  and a [Helm chart](docs/kubernetes.md) for the day when one server is not enough.
- **What we learned on the way,** in the [guides](#documentation): what a rollback cannot do, why Docker ignores your
  firewall, how a Windows program is stopped politely.

## How it works

[![service.conf is checked by the installer, which creates a systemd unit on Linux, or a scheduled task or Windows service on Windows. These run the program, container or Compose project.](docs/diagrams/overview.png)](docs/design.md)

On Linux, the installer writes a systemd unit, and nothing of the toolkit runs afterwards. On Windows, a scheduled task
runs a small script that restarts the program, keeps its log and stops it properly.

## Quick start

Download the [latest release](https://github.com/NemesLaszlo/service-deployment-toolkit/releases/latest), or clone the
repository. Then try an example.

**Linux**, with Docker:

```bash
sudo cp -r service-deployment-toolkit /opt/
cd /opt/service-deployment-toolkit
sudo ./linux/install.sh --config examples/docker/service.conf
curl http://127.0.0.1:18081/
sudo ./linux/uninstall.sh --name example-docker
```

**Windows**, with Docker Desktop, in PowerShell as administrator:

```powershell
Copy-Item -Recurse service-deployment-toolkit 'C:\Program Files\'
cd 'C:\Program Files\service-deployment-toolkit'
.\windows\install.ps1 -Config examples\docker\service.conf
curl.exe http://127.0.0.1:18081/
.\windows\uninstall.ps1 -Name example-docker
```

| Example | |
|---|---|
| [`examples/program`](examples/program/service.conf) | A Python program with a data folder |
| [`examples/docker`](examples/docker/service.conf) | A container with a volume and a read-only folder |
| [`examples/compose`](examples/compose/service.conf) | A web server and a cache |
| [`examples/job`](examples/job/service.conf) | A nightly backup of a Docker volume |

For your own application, copy [`service.conf.example`](service.conf.example) next to it. You can add the toolkit to your
project as a Git submodule, or keep it once on the server.

## Documentation

| | |
|---|---|
| [Which way to run it](docs/choosing.md) | Program, container, Compose or Kubernetes. Also: when you do not need this toolkit |
| [service.conf](docs/configuration.md) | Every key |
| [Linux](docs/linux.md) · [Windows](docs/windows.md) | Installation, daily work, accounts, what happens inside |
| [Docker and Compose](docs/docker.md) | Volumes, ports, logs, an image that fits |
| [Scheduled jobs](docs/scheduled-jobs.md) | Schedules, and jobs that can be trusted |
| [Reverse proxy](docs/reverse-proxy.md) | nginx and Apache with HTTPS |
| [Kubernetes](docs/kubernetes.md) | The Helm chart, and why its defaults are what they are |
| [Operations](docs/operations.md) | Updates, rollback, versions, backups, monitoring |
| [Security](docs/security.md) | Rights, secrets, a checklist for a new server |
| [Troubleshooting](docs/troubleshooting.md) | From the message to the reason |
| [Design](docs/design.md) | Decisions and lessons |
| [Moving from the old repositories](docs/migration.md) | For users of the three repositories that this one replaces |

## Tested on

| | |
|---|---|
| Linux | Ubuntu 24.04, Debian 13, Rocky Linux 9, with real systemd and Docker |
| Windows | Windows Server 2025, with PowerShell 5.1, a real Task Scheduler and Windows containers |
| Kubernetes | A kind cluster with the "restricted" Pod Security Standard, and the schemas of 1.30 and 1.35 |
| Proxies | nginx 1.18 and 1.31, Apache 2.4.52 and the current 2.4 |

Every change runs these tests. Docker Desktop is not among them, because GitHub's Windows machines cannot run it: there,
only the part that runs and stops the containers was tried by hand, not the installation.

## Contributing

Bug reports and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md). Please report a vulnerability
[privately](SECURITY.md).

[MIT](LICENSE) © László Nemes
