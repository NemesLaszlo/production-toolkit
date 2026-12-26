# Changelog

What users notice, newest first. There are no releases: `main` is what counts, and a server takes a fixed commit.

## 2026-12-26

- nginx, Apache and IIS: other sites cannot show the application in a frame any more, unless its own `X-Frame-Options` or
  `frame-ancestors` in its content security policy allows it. A server gets this when you set up its proxy again, and with IIS and
  win-acme at the next renewal after an update of the toolkit. If other sites are meant to embed the application, read
  [Security headers](docs/reverse-proxy.md#security-headers) first.
- IIS: `setup.ps1` has the switches `-Hsts` and `-AllowFrames`. `Strict-Transport-Security` that was switched on by hand in `web.config` got
  lost at the next certificate renewal: use `-Hsts` instead.
- Windows: an update that fails goes back to the old version also when the service writes into its log at that moment. Showing the last log
  lines could end `install.ps1` before that.
- Kubernetes: the guides ask for 1.35 or later, because 1.34 gets no fixes any more. The chart still installs on 1.34.

## 2026-12-25

The first version.

- `service.conf`: one file that describes a program, a Docker container or a Compose project, for Linux and Windows.
- Production guides for Linux, Windows Server, Docker, Kubernetes, several servers and company networks, and a page that explains every security setting.
- Linux: `install.sh` and `uninstall.sh` for systemd services and timers.
- Windows: `install.ps1`, `uninstall.ps1` and `service.ps1` for scheduled tasks and native Windows services.
- Checks before the first change, a check of the new version after the start, and the way back to the old one.
- Few rights by default: an own account and a systemd sandbox on Linux, and services in the examples that run without root.
- Reverse proxy configurations for nginx, Apache and IIS, and HAProxy as a load balancer for several servers.
- Encrypted backups with restic for files and for PostgreSQL, with a tested restore.
- `pipeline/`: deploy scripts for Linux and Windows that accept nothing but a version, and one that updates several servers in turn.
- A Helm chart for Kubernetes, with Gateway API and Ingress, and the files that a cluster needs around it.
- AI features: guides for calls to a model, RAG with Azure AI Search, matching, document workflows, safety and quality, with tested parts to
  copy in `ai/`: services and models from the settings, one function for all calls, a job worker for PostgreSQL and SQL Server, a search that
  checks rights, vectors in groups, a check of uploaded files, and an example application.
- `agents/`: a skeleton for coding agents on GitHub, with gates that no model can change.
- [Start a new project](docs/new-project.md): the way from an idea to production, and what to copy in each step.
- Diagrams for every topic, examples and tests.
- The documentation as a [website](https://nemeslaszlo.github.io/production-toolkit/) with search.
