# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-12-25

First release. It replaces the repositories Windows-and-Systemd-Service-Installer-Uninstaller, Systemd-service-automation
and Task-Scheduler-automation; see [Moving from the old repositories](docs/migration.md).

### Added

- `service.conf`: one file that describes a program, a Docker container or a Compose project, for Linux and Windows.
- Linux: `install.sh` and `uninstall.sh` for systemd services and timers.
- Windows: `install.ps1`, `uninstall.ps1` and `service.ps1` for scheduled tasks and native Windows services.
- Checks before the first change, a check of the new version after the start, and the way back to the old one.
- Reverse proxy configurations for nginx and Apache.
- A Helm chart for Kubernetes, with Gateway API and Ingress.
- Guides, examples and tests.

[Unreleased]: https://github.com/NemesLaszlo/service-deployment-toolkit/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/NemesLaszlo/service-deployment-toolkit/releases/tag/v1.0.0
