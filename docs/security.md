# Security

The question behind this page: what does an attacker get who takes over the application? The answer should be "that
application", and not "the server".

## What the toolkit does for you

| | Linux | Windows |
|---|---|---|
| Account of a program | Its own system account, no login | `LOCAL SERVICE`, or `NT SERVICE\<name>` for a native service |
| May write to | `/var/lib/<name>` and each `WRITABLE_PATH` | Each `WRITABLE_PATH` |
| Cannot change its own program and settings | Yes | Yes |
| Further limits | The sandbox of systemd | None |
| Containers | `no-new-privileges` | `no-new-privileges` |

The installer refuses to install when other users can change `service.conf`, the program, the Compose file, the secrets
or the folder they are in. Such a user could otherwise become root, or SYSTEM, with one edit and a little patience.

`service.conf` is read as text and never executed.

### Linux

With `HARDENING=yes`, a program sees a read-only file system, home folders without write access, a `/tmp` of its own and
no devices. It cannot get more rights through setuid programs, load kernel modules or create namespaces. To see the
effect: `systemd-analyze security my-app`.

When a program fails because of it, usually with "Read-only file system" or "Operation not permitted", loosen the one
setting and keep the rest:

```bash
sudo systemctl edit my-app
```

```ini
[Service]
PrivateDevices=no
```

Browsers that applications start, such as Chromium, need `RestrictNamespaces=no`.

## Secrets

`ENV` and `ARGUMENT` are visible: in the unit file, in `docker inspect`, and on Linux in the process list of every user.
A password does not belong there.

| | |
|---|---|
| `ENV_FILE=./my-app.env` | `NAME=value` lines. Linux: `sudo chmod 600`, systemd or Docker reads it as root. Windows: administrators, SYSTEM and, for a program, the service account |
| A file that the application reads itself | A read-only `VOLUME`, or [secrets in Compose](https://docs.docker.com/compose/how-tos/use-secrets/). Better than a variable, because child processes and error reports do not get it |
| No secret at all | The best one. Managed identities in the cloud, service accounts in a Windows domain, a socket on the same computer |

Docker takes a value from the file exactly as it stands. systemd removes quotes around it. Write values without quotes,
and a value that needs them into a file that the application reads itself.

Keep the file out of Git: `*.env` in `.gitignore`. A secret that was in Git once is public, even after it was deleted.
Replace it.

## Docker

**Whoever may talk to the Docker engine controls the computer.** That is true for every member of the group `docker`, for
every container that gets `/var/run/docker.sock`, and for everybody who can change a `service.conf` with `TYPE=docker`.

Good options for most images:

```ini
DOCKER_OPTION=--cap-drop=ALL
DOCKER_OPTION=--read-only
DOCKER_OPTION=--tmpfs=/tmp
DOCKER_OPTION=--memory=1g
DOCKER_OPTION=--pids-limit=200
```

An image that starts as root and then changes to another user needs some rights back, for example
`DOCKER_OPTION=--cap-add=SETUID` and `--cap-add=SETGID`.

`PORT=8080:80` is open to the network, past ufw. See [Ports](docker.md#ports).

Images get old: a version that is never updated collects known vulnerabilities. `docker scout cves IMAGE` or
[Trivy](https://trivy.dev) lists them, and Dependabot or Renovate can propose new versions.

## Checklist for a new server

- Updates install themselves: `unattended-upgrades` on Debian and Ubuntu, `dnf-automatic` on the RHEL family
- SSH with keys only, no login as root
- A firewall that lets only 80, 443 and SSH in
- Applications listen on `127.0.0.1`, behind a [reverse proxy](reverse-proxy.md) with HTTPS
- A [backup](operations.md#backups) on another computer, restored once as a test
- Somebody is told when the application does not answer

## The toolkit itself

Each release has checksums and a signed statement of which commit and workflow built it. To check a download:

```bash
gh attestation verify service-deployment-toolkit-1.0.0.tar.gz --repo NemesLaszlo/service-deployment-toolkit
```

Please report a vulnerability [privately](../SECURITY.md).
