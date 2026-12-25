# Security

Please report a vulnerability privately, through
[Report a vulnerability](https://github.com/NemesLaszlo/service-deployment-toolkit/security/advisories/new) on the
Security tab, not in a public issue. Leave real passwords, names of servers and data out of the report.

Fixes go into the latest version.

The scripts run as root or as an administrator. These count as vulnerabilities, among others: a user without such rights
can make the installer run or overwrite something, a value in `service.conf` is executed as a command, or a service gets
more rights than the documentation says. What the toolkit does for the security of your services is in
[docs/security.md](docs/security.md).
