# Production on a Linux server

From an empty server to an application that runs with few rights, is reached over HTTPS, is backed up and watched. Follow
it from top to bottom. Each step says why it is there, what to do, and how to see that it worked.

The example is an application called `my-app` at `app.example.com`, that listens on port 8080. The commands are for
Ubuntu 26.04 and Debian 13, and where they differ, for the RHEL family (Rocky, AlmaLinux, RHEL).

![Users reach the reverse proxy over HTTPS, the proxy reaches the application on the same server. Backups go to another place, monitoring looks from outside.](../diagrams/production.png)

| Step | Who usually does it | How often |
|---|---|---|
| [1 Before you start](#1-before-you-start) | Whoever plans | Once |
| [2 A safe server](#2-a-safe-server) | Administrator | Once for each server |
| [3 The toolkit](#3-the-toolkit) | Administrator | Once for each server |
| [4 The application](#4-the-application) | Developers and administrator | Once |
| [5 Secrets](#5-secrets) | Administrator | Once, and at every change |
| [6 Install](#6-install) | Administrator | Once by hand, then the pipeline |
| [7 HTTPS](#7-https) | Administrator | Once |
| [8 Backup and restore](#8-backup-and-restore) | Whoever answers for the data | Once, and a test every few months |
| [9 Monitoring](#9-monitoring) | Administrator | Once |
| [10 Update from a pipeline](#10-update-from-a-pipeline) | Developers | Every release |
| [11 Go back](#11-go-back) | Whoever is on call | When needed |
| [12 Updates of the server](#12-updates-of-the-server) | Administrator | Every month |
| [13 Before the first users](#13-before-the-first-users) | Everybody together | Once |

At the end: [what this guide does not decide for you](#what-this-guide-does-not-decide-for-you). Firewall requests, proxies, own
certificates and servers without internet: [In a company](company.md).

## 1 Before you start

**Is one server enough?** Yes, when a gap of some seconds at every update is acceptable, and an hour or two when the server
is lost. If not, you need two servers and a load balancer, or [Kubernetes](kubernetes.md).

You need:

- **A server** with a version of its distribution that still gets updates for years. Half of its memory should be free
  when the application works hard.
- **An application** that is [prepared for a server](../prepare-app.md).
- **A DNS name** that points at it.
- **A second place for backups** that does not belong to the same account, such as object storage of another provider.
- **A way in when SSH fails**: the console of your provider. Try it now. Step 2 changes SSH and the firewall.
- **A staging server** that is set up in the same way. Everything below is tried there first.

**It worked when** the name leads to the server:

```bash
getent hosts app.example.com
```

## 2 A safe server

**Updates that install themselves.** Most servers are taken over through mistakes that were repaired long ago.

```bash
# Ubuntu, Debian
sudo apt-get update && sudo apt-get -y full-upgrade
sudo apt-get install -y unattended-upgrades curl
printf '%s\n' 'APT::Periodic::Update-Package-Lists "1";' 'APT::Periodic::Unattended-Upgrade "1";' |
  sudo tee /etc/apt/apt.conf.d/20auto-upgrades

# RHEL family
sudo dnf -y upgrade
sudo dnf -y install dnf-automatic curl tar
sudo systemctl enable --now dnf-automatic-install.timer
```

**SSH only with keys.** Passwords are guessed around the clock. Your key has to be on the server already
(`ssh-copy-id you@app.example.com`), otherwise you lock yourself out.

```bash
printf '%s\n' 'PermitRootLogin no' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' |
  sudo tee /etc/ssh/sshd_config.d/00-hardening.conf
sudo sshd -t && sudo systemctl reload ssh      # RHEL family: sshd
```

The name starts with `00`, because SSH takes the first value that it finds, and some clouds bring a file of their own.
**Leave this window open**, and check in a second one that you still get in.

**A firewall that lets three ports in.** If your cloud has a firewall in front of the server, set it up as well, and allow
SSH there only from your network or VPN.

```bash
# Ubuntu, Debian
sudo apt-get install -y ufw
sudo ufw allow OpenSSH && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw enable

# RHEL family: firewalld runs already and lets SSH in
sudo firewall-cmd --permanent --add-service=http --add-service=https && sudo firewall-cmd --reload
```

**A journal that survives a restart**, so that you can see why the server went down:

```bash
sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald
```

**It worked when** SSH names the new values, the clock is right (certificates depend on it), and updates have a next run:

```bash
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication) '    # three times no
timedatectl | grep synchronized                                                                    # yes
systemctl list-timers 'apt-daily-upgrade*' 'dnf-automatic*'
```

## 3 The toolkit

Take a fixed commit and not "the newest": then every server has the same files, and you know which ones. On your computer,
`git ls-remote https://github.com/NemesLaszlo/production-toolkit main` prints the newest one, the first 40 characters. Read what you install, because it
runs as root, and put it where only root can change it:

```bash
COMMIT=0123456789abcdef0123456789abcdef01234567    # all 40 characters
curl -fsSL -o toolkit.tar.gz "https://github.com/NemesLaszlo/production-toolkit/archive/$COMMIT.tar.gz"
sudo tar -xzf toolkit.tar.gz -C /opt --no-same-owner
sudo ln -sfn "/opt/production-toolkit-$COMMIT" /opt/production-toolkit
```

A newer toolkit gets a folder of its own, and the link shows which one is used.

**It worked when** `/opt/production-toolkit/toolkit.sh` shows its commands.

## 4 The application

Each version gets a folder of its own, and `service.conf` names the current one. That makes the way back a change of one
line, see [Versions](../operations.md#versions):

![service.conf names one of several folders below releases, and the data has a folder of its own](../diagrams/releases.png)

```bash
sudo mkdir -p /opt/my-app/releases/1.0.0
sudo tar -xzf my-app-1.0.0.tar.gz -C /opt/my-app/releases/1.0.0 --no-same-owner
cd /opt/production-toolkit
sudo ./toolkit.sh new my-app --program releases/1.0.0/my-app --port 8080 --health /health --data data
sudoedit /opt/my-app/service.conf
```

`new` writes a `service.conf` that explains each of its lines. How to build and start .NET, Node.js, Python and Java:
[Linux service](../deploy/linux-service.md). This matters most:

- **It listens on `127.0.0.1`.** Then nobody can get around the reverse proxy, even when the firewall has a gap.
- **It writes only to `./data`.** Everything else is read-only for it.
- **It has an account of its own**, which `install` creates. Then only root and this account can open `/opt/my-app`. Give each application
  its own folder and its own name: whoever breaks into one of them cannot read the files of the others.
- **It has a `HEALTH_URL`.** Without one, the installer cannot tell a working version from one that only started.

An application in a container is set up in the same way, with `TYPE=docker`. For the database next to it, see
[Production with Docker](docker.md).

**It worked when** the check finds nothing. It changes nothing either:

```bash
cd /opt/production-toolkit
sudo ./toolkit.sh check my-app
```

## 5 Secrets

A password in `ENV` or `ARGUMENT` can be read by every user of the server. `ENV_FILE` is read by systemd as root, and
only the application gets the values:

```bash
sudoedit /opt/my-app/my-app.env                    # NAME=value, one in each line, without quotes. "new" has created it
```

Keep the original in the password manager of your team, and never in Git. When the company has a vault, let its agent
write this file. More: [Secrets](../security.md#secrets).

**It worked when** only root can read it:

```bash
sudo stat -c '%U %a' /opt/my-app/my-app.env        # root 600
```

## 6 Install

```bash
cd /opt/production-toolkit
sudo ./toolkit.sh install my-app
```

The installer creates the account `my-app`, writes the systemd unit, starts it and waits for `HEALTH_URL`. When something
is wrong, it removes everything again. [What happens inside](../linux.md#what-the-installer-sets-up)

**It worked when** the service runs as its own account, has few rights, listens only on this server, and comes back when
it is killed:

```bash
systemctl status my-app
systemd-analyze security my-app | tail -1          # below 3, out of 10
sudo ss -ltnp | grep 8080                          # 127.0.0.1:8080 and not 0.0.0.0 or *
sudo systemctl kill -s KILL my-app; sleep 10; systemctl is-active my-app
```

What each right is, and how to loosen a single one: [Hardening](../hardening.md#programs-on-linux). Then restart the
server once. It is better to find out today whether everything comes back.

## 7 HTTPS

Follow the steps 1 to 4 of [HTTPS with nginx](../by-hand/https.md), or of [HTTPS with Apache](../by-hand/https-apache.md) when it already runs on this
server. They get a certificate from Let's Encrypt or take the one of your company, and copy the configuration from this repository. Then come back
here. What each part of the configuration does, and a load balancer in front: [Reverse proxy](../reverse-proxy.md).

**It worked when** HTTP leads to HTTPS, old TLS is refused, and port 8080 cannot be reached. Run this on **another**
computer:

```bash
curl -sI http://app.example.com | grep -i location                      # https://app.example.com/
curl -sI https://app.example.com | head -1                              # 200, or what your application answers
curl -s --tls-max 1.1 https://app.example.com || echo "refused, good"
curl -s --max-time 5 http://app.example.com:8080 || echo "closed, good"
sudo certbot renew --dry-run                                            # on the server, with Let's Encrypt
```

When all of this has worked for some days, switch on `Strict-Transport-Security` in the configuration of the proxy.

## 8 Backup and restore

A backup on the same server is lost together with it, and a backup that nobody has restored is a hope. This one goes to
another place, is encrypted, and is one more `service.conf`:

![A job writes a dump, checks it, and a second job copies it, encrypted, to another place](../diagrams/backup.png)

```bash
sudo apt-get install -y restic                     # RHEL family: sudo dnf install -y epel-release, then restic with dnf
sudo cp -r /opt/production-toolkit/examples/files-backup /opt/my-app-backup
cd /opt/my-app-backup
sudo install -m 600 restic.env.example restic.env
sudoedit restic.env                                # the place, the keys, and a long password
sudoedit service.conf                              # NAME=my-app-backup, and the paths:
#   restic backup --host my-app /opt/my-app/data /opt/my-app/service.conf /opt/my-app/my-app.env /var/lib/my-app
```

Change `--host example` in both places. **Keep a copy of `restic.env` outside of the server.** Without its password, nobody
can read the backup, and you cannot either.

**A database** that writes at this moment cannot be copied as files. Let it write a dump first, for example with
`pg_dump`, and back up the dump. [`examples/production`](../../examples/production) does it for PostgreSQL.

**Protect the backup from this server.** Somebody who takes it over finds the keys, and would delete the backups first.
Object storage can refuse to delete for some weeks (object lock), or keep old versions.

```bash
sudo /opt/production-toolkit/toolkit.sh install my-app-backup
sudo systemctl start my-app-backup                 # a run right now
```

**It worked when** the run ended well, and the files come back **on another computer**, with nothing but `restic.env`:

```bash
systemctl status my-app-backup                     # status=0/SUCCESS
# On the other computer. This reads the file without running what is in it:
while IFS= read -r line || [ -n "$line" ]; do case $line in [A-Z]*) export "$line" ;; esac; done < restic.env
restic snapshots
restic restore latest --target ./restored
```

Then start the application there with the restored data, and measure the time. It is the answer to "how long are we down
when the server is gone?"

## 9 Monitoring

Three questions, and somebody who gets a message when the answer is bad:

| Question | How |
|---|---|
| Does it answer? | A check **from outside** every minute, on `https://app.example.com/health`: Uptime Kuma on another server, or a service such as those of your cloud. It should also warn before the certificate ends |
| Is the server well? | An agent for disk, memory and processor. Warn at 80 % of the disk: a full disk is the most frequent reason why everything stops |
| Did the jobs run? | A check that expects a message and complains when none comes (healthchecks.io, or Uptime Kuma as "push"). Add `; curl -fsS https://...` to the end of the command of the backup |

Restarts hide problems, so look at them as well: `systemctl show -p NRestarts --value my-app` should not grow.

**Logs** belong on another computer too. An intruder deletes them, and a broken server keeps them to itself. The agents of
Grafana, Elastic, Splunk and the clouds read the journal.

**It worked when** a failure on purpose reaches a person. Tell the others before you do it:

```bash
sudo systemctl stop my-app                         # wait for the message, then: sudo systemctl start my-app
```

## 10 Update from a pipeline

People who change a server by hand leave no trace, and forget a step. The pipeline should be able to choose the version,
and nothing else: a compromised pipeline then does not mean a compromised server.

![Commit, build once, staging, approval, backup, production. When the new version fails, the old one runs](../diagrams/delivery.png)

[`pipeline/deploy.sh`](../../pipeline/deploy.sh) does that. It accepts one version, changes it in `service.conf` and
runs the installer. When the new version does not come up, the old one runs again, and `service.conf` names it again.

```bash
sudo install -m 755 /opt/production-toolkit/pipeline/deploy.sh /opt/my-app/deploy.sh

sudo useradd --system --create-home --shell /bin/bash deploy
echo 'deploy ALL=(root) NOPASSWD: /opt/my-app/deploy.sh' | sudo tee /etc/sudoers.d/deploy-my-app
sudo chmod 440 /etc/sudoers.d/deploy-my-app && sudo visudo -c
```

The public key of the pipeline goes into `/home/deploy/.ssh/authorized_keys`, with the only command that it may run. SSH
puts what the pipeline sends into `SSH_ORIGINAL_COMMAND`, and the script refuses everything that is not a version:

```text
restrict,command="sudo /opt/my-app/deploy.sh \"$SSH_ORIGINAL_COMMAND\"" ssh-ed25519 AAAA... pipeline
```

The last step of the pipeline is then one line, and its exit code says whether the new version runs:

```bash
ssh deploy@app.example.com 1.1.0
```

The files of a new version have to be in `/opt/my-app/releases/1.1.0` before that. `deploy.sh` does not know where yours come
from: add the lines that download them from your package registry and check their checksum. With an image, there is nothing to copy. A Compose file
with several images needs one more line in `deploy.sh`: `BEFORE=ghcr.io/me/my-app:`.

Store the host key of the server in the pipeline, not `StrictHostKeyChecking=no`. Let production wait for the approval of a
second person.

**It worked when** a normal version installs, a broken one leaves the old one running, and everything else is refused:

```bash
ssh deploy@app.example.com 1.1.0                   # my-app is running
ssh deploy@app.example.com 'cat /etc/shadow'       # ERROR: ... is not a version
```

## 11 Go back

When the new version does not start, there is nothing to do: the installer has put the old one back. When it starts and is
wrong, install the old one:

```bash
cd /opt/production-toolkit
sudo ./toolkit.sh history my-app                   # which versions ran
sudo ./toolkit.sh update my-app 1.0.0
```

This brings the program back, and not the data. When the new version has changed the database, the old one may not be able
to read it. Make a backup before such an update, and see [What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

**It worked when** you have done it once in staging, with the version that is in production now.

## 12 Updates of the server

Security updates install themselves since step 2. A new kernel only counts after a restart:

```bash
[ ! -e /var/run/reboot-required ] || echo "restart needed"      # Ubuntu, Debian
sudo dnf needs-restarting -r                                    # RHEL family
```

Plan an hour each month for it: staging first, then production. After the restart, the address must answer without
anybody touching the server. The toolkit does not have to be updated for installed services to run.

## 13 Before the first users

Every line has a command that proves it. A line without a proof is not done. Many of them are checked by one command, which also says how
to repair what it finds:

```bash
sudo ./toolkit.sh audit my-app
```

| Done when | Proof |
|---|---|
| Nobody gets in with a password | `sudo sshd -T \| grep passwordauthentication` says no |
| Only 22, 80 and 443 are open | `nmap -Pn app.example.com` from another computer |
| Updates install themselves | `systemctl list-timers 'apt-daily-upgrade*' 'dnf-automatic*'` |
| The application is not root | `ps -o user= -p "$(systemctl show -p MainPID --value my-app)"` |
| It has few rights | `systemd-analyze security my-app \| tail -1` says less than 3 |
| Only root can read the secrets | `sudo stat -c '%U %a' /opt/my-app/my-app.env` says `root 600` |
| Other users cannot read the program | `stat -c '%U %G %a' /opt/my-app` says `root my-app 750` |
| HTTPS works, and HTTP leads to it | `curl -sI http://app.example.com` and `curl -sI https://app.example.com` |
| The certificate renews itself | `sudo certbot renew --dry-run` |
| It comes back after a restart | `sudo reboot`, then the address answers by itself |
| A bad version does no harm | `deploy.sh` with a broken version in staging ends with exit code 1, and the old one answers |
| The backup can be restored | A restore on another computer that is not older than three months |
| The backup survives an intruder | The storage refuses to delete with the keys from `restic.env` |
| An alert reaches a person | The failure on purpose in step 9 |
| It holds the expected load | A load test in staging, with `systemd-cgtop` next to it |
| Somebody is responsible | The names, and what to do for each alert, are written down where the person on call finds them |

## What this guide does not decide for you

It leads to a solid setup for one application on one server. It does not replace the rules of your company. Still open, and
yours to decide:

- **How long it may be down, and how much data may be lost.** One server means one place where everything can fail.
- **Compliance**: hardening after a standard such as the CIS Benchmarks, audit logs (`auditd`), encrypted disks, how long
  logs are kept, penetration tests.
- **Who may log in**, with accounts from the company directory and a second factor instead of keys on each server.
- **Protection of the public entrance** against overload attacks and bots, usually a service in front of the server.
- **How servers are created**: from the third one on, better with Ansible or a similar tool than by hand. The commands above
  are a good start for its first playbook.

What was tested, and how: [Tests](../design.md#tests). The steps that need a real server, a public name or a company
network (2, 7 with Let's Encrypt, 9) are not part of the automatic tests.
