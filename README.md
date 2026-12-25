<img src="site/assets/logo.svg" width="88" height="88" alt="Production Toolkit logo">

# Production Toolkit

**From an idea to production: deploy any application on Linux, Windows, Docker or Kubernetes, add AI features that people can
trust, and work with coding agents. Scripts, a Helm chart, tested parts to copy, and step by step guides.**

[![CI](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/ci.yml)
[![CodeQL](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/codeql.yml/badge.svg)](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/codeql.yml)
[![Release](https://img.shields.io/github/v/release/NemesLaszlo/production-toolkit)](https://github.com/NemesLaszlo/production-toolkit/releases/latest)
[![License: all rights reserved](https://img.shields.io/badge/license-all_rights_reserved-0b5a4c)](LICENSE)

**[Read the documentation as a website](https://nemeslaszlo.github.io/production-toolkit/)**, with search.

| You want to | Start here |
|---|---|
| Begin something new, from the idea to production | [Start a new project](docs/new-project.md) |
| Put an application into production | [Production guides](docs/production/README.md) |
| Add AI to an application: RAG, matching, document workflows | [AI in an application](docs/ai/README.md) |
| Let coding agents work in a repository | [Coding agents](docs/ai/coding-agents.md) |

## In one minute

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

**Going to production?** The [production guides](docs/production/README.md) lead step by step from an empty server or cluster
to an application that people can rely on, on [Linux](docs/production/linux.md), [Windows Server](docs/production/windows.md),
[Docker](docs/production/docker.md) and [Kubernetes](docs/production/kubernetes.md), on one server or on
[several](docs/production/several-servers.md).

[![Seven steps: a safe server, it runs, HTTPS, backup, monitoring, updates, go live](docs/diagrams/walkthrough.png)](docs/production/README.md)

## What you get

- **One file, no scripts to edit.** The same `service.conf` works on Linux and Windows.
- **Safe updates.** Everything that can fail is checked, and the new image downloaded, while the old version still runs.
- **Few rights.** Services do not run as root or administrator. On Linux, programs run in an account of their own and in the sandbox of
  systemd. The services in the container examples run without root, without capabilities and with a read-only file system.
  [Every setting, and why](docs/hardening.md).
- **[Scheduled jobs](docs/scheduled-jobs.md)** with one more line: `SCHEDULE=daily 03:00`.
- **Your data stays.** Nothing here deletes data, and services and containers of others are never touched.
- **No dependencies.** Bash or PowerShell, 5.1 or 7, which are already there.
- **The next steps, ready to use:** [nginx, Apache and IIS](docs/reverse-proxy.md) with HTTPS in front of the application,
  an [encrypted backup](docs/operations.md#backups), a [script for your pipeline](pipeline), and a
  [Helm chart](docs/kubernetes.md) for the day when one server is not enough.
- **AI features** that people can trust: [parts to copy](ai) for calls to a model, RAG with Azure AI Search, matching and long jobs, and a
  [skeleton](agents) for coding agents with gates.
- **What we learned on the way,** in the [guides](#documentation): what a rollback cannot do, why Docker ignores your
  firewall, how a Windows program is stopped politely.

## How it works

[![One server, or several behind a load balancer: service.conf and install.sh with systemd on Linux, or install.ps1 with Task Scheduler or a Windows service. A cluster: values.yaml and the Helm chart on Kubernetes. Users come in over HTTPS, with several servers through a load balancer, then nginx, Apache, IIS or a Gateway](docs/diagrams/overview.png)](docs/choosing.md)

On Linux, the installer writes a systemd unit, and nothing of the toolkit runs afterwards. On Windows, a scheduled task
runs a small script that restarts the program, keeps its log and stops it properly. On Kubernetes, the cluster does this work,
and the chart gives it the right settings.

### An update

[![You change the version. The installer checks and downloads while the old version runs, then exchanges them. When the new one does not answer, the old one is started again](docs/diagrams/update.png)](docs/operations.md#update)

Everything that can fail comes first. The interruption is the time that the new version needs to start. When it does not
answer, the old one is started again.

### A server in production

[![Users reach the reverse proxy over HTTPS, the proxy reaches the application on the same server. Backups go to another place, monitoring looks from outside](docs/diagrams/production.png)](docs/production/README.md)

### Several servers

[![Users reach a load balancer, which spreads the requests over the servers. Each one has its reverse proxy and the application. Database, cache and files are shared](docs/diagrams/several-servers.png)](docs/production/several-servers.md)

The same `service.conf` works on every server, Linux or Windows, with a program, a container or a Compose project. A load balancer
in front uses only those that answer, and [`rollout.sh`](pipeline/rollout.sh) updates one after the other, so that the
application stays available. Kubernetes does the same with pods. [All options, and what the application needs for it](docs/production/several-servers.md).

### In a company

[![Users reach the application through a load balancer or reverse proxy. The application reaches the database, the company directory and the mail server, and the internet only through a proxy. Registry, vault and certificate authority belong to the company](docs/diagrams/company.png)](docs/production/company.md)

The application is one part. [In a company](docs/production/company.md) covers the rest: the list for the firewall team, a proxy and
certificates of your own, servers without internet, findings of scanners, changing passwords, the order of a restore, and a calendar.

### Security in layers

[![Five layers of protection: firewall, reverse proxy or Gateway, account with few rights, sandbox or container, and the application, with what each one does](docs/diagrams/security.png)](docs/hardening.md)

No single layer has to be perfect. If the application has a vulnerability, the layers around it limit the damage to this
application and its data. [Every setting, and why](docs/hardening.md).

### On Kubernetes

[![Users reach the Gateway, the HTTPRoute leads to the Service and the Service to the pods. The chart also creates the objects around them](docs/diagrams/kubernetes.png)](docs/kubernetes.md)

## AI features

[![The program prepares the data, the model answers one narrow question in a fixed form, the program checks the answer, and a person accepts it](docs/diagrams/ai-step.png)](docs/ai/README.md)

Code decides what code can decide. The model gets the narrow part that is left, the program checks the answer, and a person
answers for the result. All of the [AI guides](docs/ai/README.md) follow this one pattern.

[![Search with words and meaning, check each hit in the database, pick the best pieces, let the model answer from them, look up every quote, and show the answer with its sources](docs/diagrams/rag-question.png)](docs/ai/rag.md)

[RAG](docs/ai/rag.md) answers from your own documents. The index finds them, your database decides who may see them, and every quote is
looked up before somebody reads it.

### Coding agents

[![A ticket gets a label from a person. An agent writes a one-page spec, gates check it, the owners read and merge it. A second label starts the agent that writes code and tests. Gates check it, the usual checks run, and an engineer merges with their name](docs/diagrams/agents-factory.png)](docs/ai/coding-agents.md)

The [skeleton of a software factory](docs/ai/coding-agents.md) on GitHub: the job that runs the model cannot write, the agent cannot change
what measures it, and a person signs. It is a start. Your company decides the rest, and the guide has the list of these decisions.

## Quick start

Download the [latest release](https://github.com/NemesLaszlo/production-toolkit/releases/latest), or clone the
repository. The folder of a release has the version in its name: rename it to `production-toolkit`. Then try an example.

**Linux**, with Docker:

```bash
sudo cp -r production-toolkit /opt/
cd /opt/production-toolkit
sudo ./linux/install.sh --config examples/docker/service.conf
curl http://127.0.0.1:18081/
sudo ./linux/uninstall.sh --name example-docker
```

**Windows**, with Docker Desktop, in PowerShell as administrator:

```powershell
Copy-Item -Recurse production-toolkit 'C:\Program Files\ToolkitScripts'
cd 'C:\Program Files\ToolkitScripts'
.\windows\install.ps1 -Config examples\docker\service.conf
curl.exe http://127.0.0.1:18081/
.\windows\uninstall.ps1 -Name example-docker
```

| Example | |
|---|---|
| [`examples/program`](examples/program/service.conf) | A Python program with a data folder |
| [`examples/docker`](examples/docker/service.conf) | A container with few rights, a volume and a read-only folder |
| [`examples/compose`](examples/compose/service.conf) | A web server and a cache |
| [`examples/job`](examples/job/service.conf) | A nightly backup of a Docker volume |
| [`examples/files-backup`](examples/files-backup/service.conf) | A nightly, encrypted backup of files in another place |
| [`examples/production`](examples/production) | An application with its database, set up for production, with backup and restore |
| [`helm/examples`](helm/examples) | Values for Kubernetes: web application, storage, worker, job, staging and production |

For your own application, copy [`service.conf.example`](service.conf.example) next to it. You can add the toolkit to your
project as a Git submodule, or keep it once on the server.

## Documentation

| | |
|---|---|
| **[Start a new project](docs/new-project.md)** | From the idea to production, with what to copy in each step |
| **[Production guides](docs/production/README.md)** | [Linux](docs/production/linux.md) · [Windows Server](docs/production/windows.md) · [Docker](docs/production/docker.md) · [Several servers](docs/production/several-servers.md) · [In a company](docs/production/company.md) · [Kubernetes](docs/production/kubernetes.md), from an empty server to the first users |
| **[AI in an application](docs/ai/README.md)** | [Services and models](docs/ai/configuration.md) · [Calling a model](docs/ai/model-calls.md) · [RAG with Azure AI Search](docs/ai/rag.md) · [Matching](docs/ai/matching.md) · [Document workflows](docs/ai/documents.md) · [Safety](docs/ai/safety.md) · [Quality](docs/ai/quality.md) · [Coding agents](docs/ai/coding-agents.md) |
| [Hardening](docs/hardening.md) | Every security setting, where it is, and why |
| [Which way to run it](docs/choosing.md) | Program, container, Compose or Kubernetes. Also: when you do not need this toolkit |
| [service.conf](docs/configuration.md) | Every key |
| [Linux](docs/linux.md) · [Windows](docs/windows.md) | Installation, daily work, accounts, what happens inside |
| [Docker and Compose](docs/docker.md) | Volumes, ports, logs, an image that fits |
| [Scheduled jobs](docs/scheduled-jobs.md) | Schedules, and jobs that can be trusted |
| [Reverse proxy](docs/reverse-proxy.md) | nginx, Apache and IIS with HTTPS |
| [Kubernetes](docs/kubernetes.md) | The [Helm chart](helm), why its defaults are what they are, and [what the cluster needs around it](kubernetes) |
| [Operations](docs/operations.md) | Updates, rollback, versions, backups, monitoring |
| [Security](docs/security.md) | Rights, secrets, a checklist for a new server |
| [Troubleshooting](docs/troubleshooting.md) | From the message to the reason |
| [Design](docs/design.md) | Decisions and lessons |

## Tested on

| | |
|---|---|
| Linux | Ubuntu 26.04 and 24.04, Debian 13, Rocky Linux 10 and 9, with real systemd and Docker |
| Windows | Windows Server 2025, everything in PowerShell 5.1 and in PowerShell 7, with a real Task Scheduler and Windows containers |
| Kubernetes | A kind cluster with 1.37 and the "restricted" Pod Security Standard, and the schemas of 1.34 and 1.38 |
| Proxies | nginx 1.18 and 1.31, Apache 2.4.52 and the current 2.4, IIS 10. HAProxy 2.8 and 3.4 in front of two servers that stop one after the other |
| Backup | The database and the files are lost, and come back from the encrypted copy |
| AI parts | .NET 10 against a server that answers like the model. The job queue in PostgreSQL 19 and SQL Server 2025 with eight workers. The search templates against Microsoft's description of the API, not against a real Azure service |
| Coding agents | The gates against changes that must not pass, in a temporary repository. Not with a real agent |

Every change runs these tests. Docker Desktop is not among them, because GitHub's Windows machines cannot run it: there,
only the part that runs and stops the containers was tried by hand, not the installation.

## Contributing

Bug reports and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md). Please report a vulnerability
[privately](SECURITY.md).

## License

© 2026 László Nemes, [all rights reserved](LICENSE). Everybody can read this repository and learn from it. To use, copy or change
something, you need permission: [open an issue](https://github.com/NemesLaszlo/production-toolkit/issues) and say what you want to
use and where. When a guide says "copy", it speaks to people who have this permission.
