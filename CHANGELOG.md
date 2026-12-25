# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-12-25

First release. It replaces the repositories Windows-and-Systemd-Service-Installer-Uninstaller, Systemd-service-automation
and Task-Scheduler-automation; see [Moving from the old repositories](docs/migration.md).

### Added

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
  copy in `ai/`.
- `agents/`: a skeleton for coding agents on GitHub, with gates that no model can change.
- [Start a new project](docs/new-project.md): the way from an idea to production, and what to copy in each step.
- Diagrams for every topic, examples and tests.
- The documentation as a [website](https://nemeslaszlo.github.io/service-deployment-toolkit/) with search.

[Unreleased]: https://github.com/NemesLaszlo/service-deployment-toolkit/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/NemesLaszlo/service-deployment-toolkit/releases/tag/v1.0.0
