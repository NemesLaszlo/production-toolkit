# Production with Docker

An application with its database on one Linux server, in containers: few rights, no open ports, a backup that was restored
as a test. Follow it from top to bottom. Each step says why it is there, what to do, and how to see that it worked.

Everything is in [`examples/production`](../../examples/production). Miniflux, a small news reader, stands in for your
application, and PostgreSQL is its database. Go through the guide once with the example, then replace the application.
The automatic tests of this repository do the same, including the loss of the data and the restore.

![The Compose project: the reverse proxy reaches the application on 127.0.0.1, the application reaches the database in a network of their own](../diagrams/compose.png)

| Step | Who usually does it | How often |
|---|---|---|
| [1 The server](#1-the-server) | Administrator | Once for each server |
| [2 The files](#2-the-files) | Developers and administrator | Once |
| [3 Secrets](#3-secrets) | Administrator | Once |
| [4 Install](#4-install) | Administrator | Once by hand, then the pipeline |
| [5 HTTPS](#5-https) | Administrator | Once |
| [6 Backup](#6-backup) | Whoever answers for the data | Once |
| [7 Restore](#7-restore) | Whoever answers for the data | Now, and every few months |
| [8 Monitoring](#8-monitoring) | Administrator | Once |
| [9 Update and go back](#9-update-and-go-back) | Developers | Every release |
| [10 Your own application](#10-your-own-application) | Developers | Once |
| [11 Before the first users](#11-before-the-first-users) | Everybody together | Once |

At the end: [what this guide does not decide for you](#what-this-guide-does-not-decide-for-you). Firewall requests, proxies, own
certificates and servers without internet: [In a company](company.md).

## 1 The server

Do the steps [1 to 3 of the Linux guide](linux.md#1-before-you-start): updates, SSH, firewall and the toolkit are the same.
Then install [Docker Engine](https://docs.docker.com/engine/install/) from the packages of Docker, not from those of the
distribution or as a snap. They are often older, and the snap cannot read all folders.

One setting for every container on the server, in `/etc/docker/daemon.json`. It limits the size of logs, which otherwise
fill the disk:

```json
{ "log-driver": "local" }
```

If the file exists, add `"log-driver": "local"` inside its braces, with a comma to the entry before. `sudo dockerd --validate` finds a typing error, which would
keep Docker from starting.

Then `sudo systemctl restart docker`. An update of Docker does the same, and restarts all containers with it: the services
come back by themselves after some seconds.

**Nobody belongs in the group `docker`.** Whoever is in it is root without a password. Use `sudo docker`.

**It worked when** the setting is there, and the group is empty:

```bash
sudo docker info --format '{{.LoggingDriver}}'      # local
sudo docker compose version
getent group docker                                # nothing after the last colon
```

## 2 The files

```bash
sudo cp -r /opt/production-toolkit/examples/production /opt/my-app
cd /opt/my-app && ls
```

| File | What it is |
|---|---|
| [`compose.yaml`](../../examples/production/compose.yaml) | The application and the database. Every setting has a comment that says why |
| [`service.conf`](../../examples/production/service.conf) | Makes a service of it: starts with the server, updates with a way back |
| [`create-secrets.sh`](../../examples/production/create-secrets.sh) | Creates the passwords |
| [`backup/`](../../examples/production/backup/service.conf) | A job: every night a dump of the database |
| [`offsite/`](../../examples/production/offsite/service.conf) | A job: an encrypted copy of the dumps in another place |

What makes this a setup for production, and not one from a tutorial:

- **No container runs as root**, none has capabilities, and none can change its own files. The database too.
- **Only `127.0.0.1` has a port**, and only that of the application. Docker opens other ports past the firewall.
- **The database has no way to the internet.** Its network is `internal`.
- **Passwords are files**, not variables. `docker inspect` does not show them.
- **Memory and processes have a limit**, so that one container cannot take down the server.
- **Fixed versions**, so that an update is a decision.

Each one with its reason: [Hardening](../hardening.md#containers).

The names `example-production`, `example-production-backup` and `example-production-offsite` stay for this first round,
because the commands below use them. Step 10 changes them.

## 3 Secrets

```bash
sudo ./create-secrets.sh
```

It creates random passwords in `secrets/`, once. Running it again changes nothing: a new password for a database that already
runs would lock the application out. Copy the files into the password manager of your team.

**It worked when** only root gets into the folder, and Git does not see it:

```bash
sudo stat -c '%U %a %n' secrets        # root 700 secrets
```

## 4 Install

```bash
cd /opt/production-toolkit
sudo ./toolkit.sh install /opt/my-app
```

The installer checks the files, downloads the images, starts the project and waits until the application answers.

**It worked when** you can sign in, nobody runs as root, and the database has no open port:

```bash
systemctl status example-production
curl -u "admin:$(sudo cat /opt/my-app/secrets/admin_password)" http://127.0.0.1:18083/v1/me
sudo docker top example-production-app-1 -o pid,user,args
sudo docker top example-production-db-1 -o pid,user,args      # no root in either list
sudo docker port example-production-db-1                      # nothing
sudo ss -ltnp | grep docker                                   # only 127.0.0.1
```

`docker top` shows the names of the server for the numbers of the container, so another name, or only a number, is normal.

## 5 HTTPS

[Step 7 of the Linux guide](linux.md#7-https), with `127.0.0.1:18083` as the address of the application.

**It worked when** its checks from another computer pass, above all the one that nobody reaches port 18083.

## 6 Backup

![A job writes a dump, checks it, and a second job copies it, encrypted, to another place](../diagrams/backup.png)

**The dump.** A copy of the files of a running database is broken. `pg_dump` asks the database for a consistent state. The
job checks the dump before it gets its final name, and deletes dumps older than 14 days.

**The copy in another place.** restic encrypts the dumps and what else is needed to build the server again, and sends them
to a storage that does not belong to the same account. It reads a part back to see that it is fine.

```bash
cd /opt/my-app/offsite
sudo install -m 600 restic.env.example restic.env
sudoedit restic.env                                      # the place, the keys, and a long password

cd /opt/production-toolkit
sudo ./toolkit.sh install /opt/my-app/backup
sudo ./toolkit.sh install /opt/my-app/offsite
sudo systemctl start example-production-backup           # both right now, one after the other
sudo systemctl start example-production-offsite
```

**Keep a copy of `restic.env` outside of the server.** Without its password, nobody can read the backup, and you cannot either.
Let the storage refuse to delete for some weeks (object lock), because an attacker on a compromised server has the keys.

**It worked when** both logs end well, and both jobs have a next run:

```bash
journalctl -u example-production-backup -n 5             # Wrote /dumps/app-...
journalctl -u example-production-offsite -n 5            # no errors were found
systemctl list-timers 'example-production-*'
```

**How much can be lost?** Up to a day with this schedule. If that is too much, run the backup every hour
(`SCHEDULE=every 1h`), or take a managed database that can go back to any minute.

## 7 Restore

Do it now, before there are users. A backup that nobody has restored is a hope.

On a new server, do steps 1 and 2. Then get the files back, with nothing but `restic.env`:

```bash
cd /opt/my-app
sudo docker run --rm --env-file offsite/restic.env -v "$PWD/restored:/restored" restic/restic:0.20.0 \
  restore latest --target /restored
sudo find restored -name '*.dump'
sudo cp -a restored/data/secrets .
```

Install the service, which starts with an empty database. Stop the application, load the newest dump, start it again:

```bash
cd /opt/production-toolkit && sudo ./toolkit.sh install /opt/my-app
cd /opt/my-app
sudo docker stop example-production-app-1
sudo sh -c 'docker exec -i example-production-db-1 pg_restore -U app -d app --clean --if-exists --single-transaction \
  < "$(ls -t restored/data/dumps/*.dump | head -1)"'
sudo systemctl restart example-production
```

`--single-transaction` loads everything or nothing. On a server that still runs, the same commands go back to the last
dump, and **replace what came after it**.

**It worked when** you sign in with the old password and see the old data. Write down how long it took: this is how long you
are down when the server is gone.

## 8 Monitoring

[Step 9 of the Linux guide](linux.md#9-monitoring). For this example, the address to ask is `/healthcheck`. Watch as well:

```bash
sudo docker compose -p example-production ps             # healthy
sudo docker stats --no-stream                            # how close each one is to its limit
sudo docker system df                                    # old images
```

Old images stay on the disk after each update. Once a month, `sudo docker image prune --all --filter until=720h` removes
those that no container uses and that were built more than 30 days ago. Going back to one of them downloads it again, so your
registry has to keep the last versions.

A container that reaches its memory limit is ended by the kernel, and starts again. This finds it:
`journalctl -k | grep -i 'out of memory'`.

## 9 Update and go back

![An update: checks and download while the old version runs, then a short gap, then the new version or the old one again](../diagrams/update.png)

```bash
cd /opt/production-toolkit
sudo ./toolkit.sh update example-production 2.3.7 --image miniflux/miniflux      # the version that you want
```

This writes the version into `compose.yaml` and installs. When the new version does not answer, the old one runs again, and
`compose.yaml` names it again. Going back later is the same command with the old version.

For any other change, edit `compose.yaml` and run `sudo ./toolkit.sh install example-production`. The service runs with a copy of the file,
so an edit changes nothing before that. Best keep the file in Git.

From a pipeline, [step 10 of the Linux guide](linux.md#10-update-from-a-pipeline) does it with `deploy.sh`, which also
changes `compose.yaml` back. Set `BEFORE` to the name of your image, for example `ghcr.io/me/my-app:`.

- **Before each update that changes the database**, run the backup: `sudo systemctl start example-production-backup`.
- **Images are part of your application.** `docker scout cves IMAGE` or [Trivy](https://trivy.dev) list known mistakes in
  them. Dependabot and Renovate propose new versions.
- **PostgreSQL 19.0 to 19.1** is a normal update. **19 to 20** is not: the new version does not read the old files. Make a
  dump, start the new version with a new volume, and restore, as in step 7.

**It worked when** a version that does not exist changes nothing. Try it in staging: the installer ends with an error, and
the application still answers.

## 10 Your own application

1. Change `NAME` in the three `service.conf` files, for example to `my-app`, `my-app-backup` and `my-app-offsite`. The network
   in `backup/service.conf` starts with the name of the service: `--network=my-app_backend`. `RESTIC_HOST` in
   `offsite/service.conf` is the name under which the copies are kept.
2. Replace the service `app` in `compose.yaml`: the image, the port, the health check and the names of the variables. Most
   applications accept a file for a password, often as `..._FILE`. If yours does not, let it read
   `/run/secrets/...` in its start script.
3. Start it with the strict settings, and loosen only what the log complains about. The
   [table of messages](../hardening.md#containers) says which setting belongs to which message.
4. Another database? The idea stays the same: its own dump program, a check, an own network, a fixed version.
   `mariadb-dump --single-transaction` does it for MariaDB.

**It worked when** steps 4 to 7 pass with your application.

## 11 Before the first users

All lines of the [Linux guide](linux.md#13-before-the-first-users) for the server, and these. The first two are about the
application and the database: the two backup jobs run as root, with one right each, because they read files of several users.

| Done when | Proof |
|---|---|
| No container runs as root | `sudo docker top NAME -o pid,user` for each one |
| No container has special rights | `sudo docker inspect -f '{{.HostConfig.CapAdd}} {{.HostConfig.Privileged}}' NAME` says `[] false` |
| No container can change its own files | `sudo docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' NAME` says `true` |
| No container has the Docker socket | `sudo docker inspect -f '{{.HostConfig.Binds}}' NAME` does not show `docker.sock` |
| Only the application has a port, on `127.0.0.1` | `sudo docker ps --format '{{.Names}} {{.Ports}}'` |
| No password is in the settings | `sudo docker inspect NAME \| grep -i password` shows only paths |
| Every container has a limit | `sudo docker stats --no-stream` shows a limit below the memory of the server |
| Every image has a fixed version | `sudo docker ps --format '{{.Image}}'` |
| The images have no known, serious mistakes | `docker scout cves IMAGE` |
| The backup can be restored | Step 7, not older than three months |

## What this guide does not decide for you

It leads to a solid setup for one application on one server. The [list of the Linux guide](linux.md#what-this-guide-does-not-decide-for-you)
applies here too. For containers, these are open as well:

- **A database in a container or a managed one.** The container is fine when a gap and the loss of the last hours are
  acceptable. A managed database costs more and takes over updates, copies and going back to any minute.
- **A registry of your own**, with a scan and signatures, so that the server only gets images that you have checked, and also
  when Docker Hub is down.
- **More than one server.** Then only the application runs on each of them. The database, and everything else that they share, moves to a place
  of its own. Otherwise each server would have its own data. See [Several servers](several-servers.md).
