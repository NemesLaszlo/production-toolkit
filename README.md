<img src="site/assets/logo.svg" width="88" height="88" alt="Production Toolkit logo">

# Production Toolkit

**From an idea to production: deploy any application on Linux, Windows, Docker or Kubernetes, add AI features that people can
trust, and work with coding agents. Scripts, a Helm chart, tested parts to copy, and step by step guides.**

[![CI](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/ci.yml)
[![CodeQL](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/codeql.yml/badge.svg)](https://github.com/NemesLaszlo/production-toolkit/actions/workflows/codeql.yml)
[![License: PolyForm Shield 1.0.0](https://img.shields.io/badge/license-PolyForm_Shield_1.0.0-0b5a4c)](LICENSE)

**[Read the documentation as a website](https://nemeslaszlo.github.io/production-toolkit/)**, with search.

| You want to | Start here |
|---|---|
| Make an application ready for a server: health check, settings, logs, data, stop | [Prepare your application](docs/prepare-app.md) |
| **Get an application onto a server or a cluster, today** | **[Deploy your first app](docs/first-app.md)** |
| Begin something new, from the idea to production | [Start a new project](docs/new-project.md) |
| See which parts belong around an application, at a client or hosted: databases, Active Directory, networks | [Plan the infrastructure](docs/infrastructure.md) |
| Make it ready for real users | [Go live on Linux](docs/by-hand/go-live-linux.md) or [on Windows](docs/by-hand/go-live-windows.md) |
| Add AI to an application: answers from your own documents (RAG), matching, document workflows | [AI in an application](docs/ai/README.md) |
| Let coding agents work in a repository | [Coding agents](docs/ai/coding-agents.md) |

[![Your application in the middle, with six numbers. 1: it says whether it works, when the update and the monitoring ask. 2: it reads its settings and passwords from outside. 3: it listens where you tell it to, and users come through a proxy. 4: it writes its messages to the screen, and they arrive in the log. 5: it keeps its data in one folder, which the backup copies. 6: it finishes its work and stops, when systemd, Docker or Kubernetes tells it to](docs/diagrams/app-and-server.png)](docs/prepare-app.md)

## Two ways, the same result

Your application starts with the server, comes back after a crash, runs with few rights, and an update that fails goes back to the old version. You
get there **step by step**, with a ready file or a small script for each step, or **with one command**, which reads a `service.conf`.
[Which way fits you](docs/first-app.md#1-where-should-it-run-and-how-do-you-want-to-work)

The way with one command looks like this:

```bash
sudo ./toolkit.sh new my-app             # asks a few questions and writes /opt/my-app/service.conf
sudo ./toolkit.sh check my-app           # looks for problems and changes nothing
sudo ./toolkit.sh install my-app         # starts it, now and after every restart
sudo ./toolkit.sh audit my-app           # shows what is still missing for production
```

This is all that `service.conf` needs for a container. On Windows, the command is `.\toolkit.ps1`:

```ini
NAME=my-app
TYPE=docker
IMAGE=ghcr.io/me/my-app:1.2.3
PORT=127.0.0.1:8080:80
VOLUME=my-app-data:/data
HEALTH_URL=http://127.0.0.1:8080/health
```

`PORT` has three parts: who can reach it (`127.0.0.1`: only this server), the port on the server, and the port in the container. `VOLUME` keeps the
folder `/data` of the container when the container is replaced. `HEALTH_URL` is the address that is asked whether the application works.
[What each line becomes](docs/scripts.md#what-one-line-in-serviceconf-becomes)

| Where it runs | Step by step | With one command |
|---|---|---|
| Linux, as a systemd service | [Deploy on Linux](docs/by-hand/linux.md) | [Linux service](docs/deploy/linux-service.md) |
| Docker | [Deploy with Docker](docs/by-hand/docker.md) | [Docker image](docs/deploy/docker-image.md) |
| Kubernetes | [Deploy to Kubernetes](docs/by-hand/kubernetes.md) | [Kubernetes](docs/deploy/kubernetes.md) |
| Windows Server with IIS, for ASP.NET Core and sites made of files | [Deploy to IIS](docs/by-hand/iis.md) | [Windows with IIS](docs/deploy/iis.md) |
| Windows Server, any other program, also Node.js, Java and Python | [Deploy on Windows](docs/by-hand/windows-service.md) | [Windows service](docs/deploy/windows-service.md) |

**What is each file for?** [Which script does what](docs/scripts.md) names all of them, and what they change.

**Going to production?** Step by step, the last page is [Go live on Linux](docs/by-hand/go-live-linux.md) or [on Windows](docs/by-hand/go-live-windows.md), and
the page for Kubernetes has these steps itself. With a `service.conf`, [Production in depth](docs/production/README.md) leads from an empty server or cluster
to an application that people can rely on, on [Linux](docs/production/linux.md), [Windows Server](docs/production/windows.md),
[Docker](docs/production/docker.md) and [Kubernetes](docs/production/kubernetes.md), on one server or on
[several](docs/production/several-servers.md).

[![Seven steps: a safe server, it runs, HTTPS, backup, monitoring, updates, go live](docs/diagrams/walkthrough.png)](docs/production/README.md)

## What you get

- **Files and scripts you can read.** Take [the single parts](docs/scripts.md) step by step, or let one `service.conf` do it, the same on Linux and
  Windows.
- **Ready for production, and you can see it.** `audit` checks the service and the server, and says how to repair what it finds.
- **Images that fit.** [Dockerfiles](docker) for .NET, Node.js, Python, Java and static sites, and a check for any image.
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

[![One server, or several behind a load balancer: step by step, or with service.conf and one command. systemd runs the application on Linux, and a scheduled task, a Windows service or IIS on Windows. A cluster: values.yaml and the Helm chart on Kubernetes. Users come in over HTTPS, with several servers through a load balancer, then nginx, Apache, IIS or a Gateway](docs/diagrams/overview.png)](docs/choosing.md)

On Linux, the installer writes a systemd unit, and nothing of the toolkit runs afterwards. On Windows, a scheduled task
runs a small script that restarts the program, keeps its log and stops it properly. On Kubernetes, the cluster does this work,
and the chart gives it the right settings.

### An update

[![An update: the checks run while the old version still works. Then the versions are exchanged. When the new one does not answer, the old one is started again](docs/diagrams/update.png)](docs/operations.md#update)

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

Clone the repository, and try an example:

```bash
git clone https://github.com/NemesLaszlo/production-toolkit.git
```

**Linux**, with Docker:

```bash
sudo cp -r production-toolkit /opt/
cd /opt/production-toolkit
sudo ./toolkit.sh install examples/docker
curl http://127.0.0.1:18081/
sudo ./toolkit.sh uninstall example-docker
```

**Windows**, with Docker Desktop, in PowerShell as administrator:

```powershell
Copy-Item -Recurse production-toolkit 'C:\Program Files\ToolkitScripts'
cd 'C:\Program Files\ToolkitScripts'
.\toolkit.ps1 install examples\docker
curl.exe http://127.0.0.1:18081/
.\toolkit.ps1 uninstall example-docker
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

For your own application, read [Prepare your application](docs/prepare-app.md) first, and then follow [Deploy your first app](docs/first-app.md). You
can add the toolkit to your project as a Git submodule, or keep it once on the server.

## Documentation

| | |
|---|---|
| **[Which script does what](docs/scripts.md)** | Every file of the toolkit, when you need it, and what it changes |
| **Deploy step by step** | [Linux service](docs/by-hand/linux.md) · [Docker](docs/by-hand/docker.md) · [Kubernetes](docs/by-hand/kubernetes.md) · HTTPS with [nginx](docs/by-hand/https.md) or [Apache](docs/by-hand/https-apache.md) · [IIS](docs/by-hand/iis.md) · [Windows](docs/by-hand/windows-service.md) · Go live on [Linux](docs/by-hand/go-live-linux.md) or [Windows](docs/by-hand/go-live-windows.md) |
| **Deploy with one command, and `service.conf`** | [Linux service](docs/deploy/linux-service.md) · [Docker image](docs/deploy/docker-image.md) · [Kubernetes](docs/deploy/kubernetes.md) · [Windows with IIS](docs/deploy/iis.md) · [Windows service](docs/deploy/windows-service.md) |
| **[Start a new project](docs/new-project.md)** | From the idea to production, in seven steps |
| **[Plan the infrastructure](docs/infrastructure.md)** | At a client or hosted by you, clients kept apart, sign-in with Active Directory or an identity provider, the internal database |
| **[Prepare your application](docs/prepare-app.md)** | The six things that an application needs on a server, with examples for Node.js, Python, .NET and Java |
| **[Production in depth](docs/production/README.md)** | [Linux](docs/production/linux.md) · [Windows Server](docs/production/windows.md) · [Docker](docs/production/docker.md) · [Several servers](docs/production/several-servers.md) · [In a company](docs/production/company.md) · [Kubernetes](docs/production/kubernetes.md), from an empty server to the first users |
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

© 2026 László Nemes, [PolyForm Shield 1.0.0](LICENSE). In short, and only the license itself counts:

- **You may use, copy and change everything here for free**, also at work, and to run applications that you sell.
- **You may not make a product out of it that competes with this toolkit**, not even a free one.
- **When you pass parts of it on to others**, give them the address of the license, https://polyformproject.org/licenses/shield/1.0.0, and the line
  that starts with `Required Notice:` in [`LICENSE`](LICENSE).

This is not an open source license as the Open Source Initiative defines it. For anything else,
[ask](https://github.com/NemesLaszlo/production-toolkit/issues).
