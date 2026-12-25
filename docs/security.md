# Security

The goal: a vulnerability in one application must not cost you the server or the other applications. Several layers work
together for that.

![Five layers of protection: firewall, reverse proxy or Gateway, account with few rights, sandbox or container, and the application, with what each one does](diagrams/security.png)

## What the toolkit does for you

| | Linux | Windows |
|---|---|---|
| Account of a program | Its own system account, no login | `LOCAL SERVICE`, or `NT SERVICE\<name>` for a native service |
| May write to | `/var/lib/<name>` and each `WRITABLE_PATH` | Each `WRITABLE_PATH` |
| Cannot change its own program and settings | Yes | Yes |
| Further limits | [The sandbox of systemd](hardening.md#programs-on-linux) | None |
| Containers | `no-new-privileges`, a note when the image runs as root | The same |

The installer refuses to install when other users can change `service.conf`, the program, the Compose file, the secrets
or the folder they are in. Such a user could otherwise become root, or SYSTEM, with one edit and a little patience.

`service.conf` is read as text and never executed.

### Links

The service can write to its data folder, so it could replace that folder with a link to another one, and wait for the next
installation to give it rights there. The installers do not follow such links. The one for Windows stops when it finds one.

**[Hardening](hardening.md) lists every single setting**, where it is, why, and what to change when an application cannot
live with it.

## Secrets

`ENV` and `ARGUMENT` are visible: in the unit file, in `docker inspect`, and on Linux in the process list of every user.
A password does not belong there.

| | |
|---|---|
| `ENV_FILE=./my-app.env` | `NAME=value` lines. Linux: `sudo chmod 600`, systemd or Docker reads it as root. Windows: administrators, SYSTEM and, for a program, the service account. The installer says when others can read it, and prints the command |
| A file that the application reads itself | A read-only `VOLUME`, or [secrets in Compose](https://docs.docker.com/compose/how-tos/use-secrets/). Better than a variable, because child processes and error reports do not get it |
| No secret at all | The best one. Managed identities in the cloud, service accounts in a Windows domain, a socket on the same computer |

Docker takes a value from the file exactly as it stands. systemd removes quotes around it. Write values without quotes,
and a value that needs them into a file that the application reads itself.

Keep the file out of Git: `*.env` in `.gitignore`. A secret that was in Git once is public, even after it was deleted.
Replace it.

## Docker

**Whoever may talk to the Docker engine controls the computer.** That is true for every member of the group `docker`, for
every container that gets `/var/run/docker.sock`, and for everybody who can change a `service.conf` with `TYPE=docker`.

The container itself should have few rights. [Which settings, and why](hardening.md#containers). All examples have them.

`PORT=8080:80` is open to the network, past ufw. See [Ports](docker.md#ports).

Images get old: a version that is never updated collects known vulnerabilities. `docker scout cves IMAGE` or
[Trivy](https://trivy.dev) lists them, and Dependabot or Renovate can propose new versions.

## Checklist for a new server

The [production guides](production/README.md) have the commands, and a proof for each line.

- Updates install themselves: `unattended-upgrades` on Debian and Ubuntu, `dnf-automatic` on the RHEL family
- SSH with keys only, no login as root
- A firewall that lets only 80, 443 and SSH in
- Applications listen on `127.0.0.1`, behind a [reverse proxy](reverse-proxy.md) with HTTPS
- A [backup](operations.md#backups) on another computer, restored once as a test
- Somebody is told when the application does not answer

## The toolkit itself

Use a fixed commit on every server, as in step 3 of the production guides. The archive comes from GitHub over HTTPS. Do you want to check
it as well? Then use `git clone` and `git checkout COMMIT` instead: the number is calculated from the files, and Git calculates it again.
Read the changes before you take a newer one.

Please report a vulnerability [privately](../SECURITY.md).
