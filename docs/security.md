# Security

The goal: a vulnerability in one application must not cost you the server or the other applications. Several layers work
together for that.

![Five layers of protection: firewall, reverse proxy or Gateway, account with few rights, sandbox or container, and the application, with what each one does](diagrams/security.png)

## What the toolkit does for you

| | Linux | Windows |
|---|---|---|
| Account of a program | Its own system account, no login | Its own local account in no group, whose password nobody knows, or `NT SERVICE\<name>` for a native service |
| May write to | `/var/lib/<name>` and each `WRITABLE_PATH` | Each `WRITABLE_PATH` |
| Cannot change its own program and settings | Yes | Yes |
| Other users and other applications cannot read its program | Yes, for a program in a folder with the name of the service. The first installation closes it, and prints a `NOTE` when it cannot | The same for a program and for an ASP.NET Core application in IIS, without the `NOTE` |
| Further limits | [The sandbox of systemd](hardening.md#programs-on-linux) | None |
| Containers | `no-new-privileges`, a note when the image runs as root | The same |

The installer refuses to install when other users can change `service.conf`, the program, the Compose file, the secrets
or the folder they are in. Such a user could otherwise become root, or SYSTEM, with one edit and a little patience.

`service.conf` is read as text and never executed.

### One user for each application

Every application should run as a user that nothing else uses, and only this user should reach its files. When several applications run on one
server, this decides how much somebody gets who breaks into one of them:

![Two applications on one server, each with a user of its own. A user reads its program, writes its data, and cannot open the files of the other application. When somebody breaks into one, its data and passwords are in danger, and the other application stays safe](diagrams/own-user.png)

- **The program belongs to root or the administrators, and its user can only read it.** The owner of a file can always change it, also when it is
  read-only. If the program belonged to its own user, an intruder could replace it, and would still be there after a restart.
- **The data belongs to the user of the application**, because it has to write there, and nowhere else.
- **On Linux**, the installer does this for a program that has no `ACCOUNT` in its `service.conf`, in a folder with the name of the service, such as
  `/opt/my-app`. It creates the user, and closes the folder for everybody else. In other cases the folder stays as it is, and a `NOTE` says why:
  [Where to put the application](linux.md#where-to-put-the-application). Step by step, you do it yourself in [step
  2](by-hand/linux.md#2-create-the-account-and-the-folders).
- **In IIS** as well: every site has a pool with an identity of its own.
- **For other programs on Windows, look at the account.** With `service.conf`, a program that is not written as a Windows service runs as `LOCAL
  SERVICE`. All programs with this account can read the files of each other. With more than one application, give each one [an account of its
  own](windows.md#accounts).
- **An application that was installed before 2026-12-27 can still be open for reading.** `audit` and `production-check` tell you, and print the
  command that closes it.

### Links

The service can write to its data folder, so it could replace that folder with a link to another one, and wait for the next
installation to give it rights there. The installers do not follow such links. The one for Windows stops when it finds one.

**[Hardening](hardening.md) lists every single setting**, where it is, why, and what to change when an application cannot
live with it.

## Secrets

`ENV` and `ARGUMENT` are visible: in the unit file, in `docker inspect`, and on Linux in the process list of every user. A password does not belong
there. How your application reads it from outside: [Settings and passwords](prepare-app.md#2-settings-and-passwords-come-from-outside).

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
- Applications [listen on `127.0.0.1`](prepare-app.md#3-it-listens-where-you-tell-it-to), behind a [reverse proxy](reverse-proxy.md) with HTTPS
- A [backup](operations.md#backups) on another computer, restored once as a test
- Somebody is told when the application does not answer

## The toolkit itself

The scripts run as root, so decide yourself when they change. `git clone` gives you the newest state of the day. A commit is one exact state, with a
number of its own. Read the changes, and then use the same commit on every server:

```bash
sudo git -C /opt/production-toolkit checkout COMMIT          # the 40 characters from the page of the repository on GitHub
```

Git calculates this number from the files, so it also shows that nobody has changed them on the way. The
[production guides](production/linux.md#3-the-toolkit) do the same without Git: they download the files of one commit as an archive, over HTTPS.

Please report a vulnerability [privately](../SECURITY.md).
