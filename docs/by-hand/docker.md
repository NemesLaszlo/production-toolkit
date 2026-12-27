# Deploy with Docker

Your application becomes an image, and runs on a server with Docker Compose, step by step. For each step there is a ready file or a
small script in the toolkit: you copy it, change a few lines, and see what happens. About 50 minutes. Then come [HTTPS](https.md) and
[Go live on Linux](go-live-linux.md), and your application is ready for its users.

There is also a shorter way, in which one file, `service.conf`, describes everything on the server and one command does all steps:
[Docker image with one command](../deploy/docker-image.md).

**You need** Docker on your computer, a server with [Docker](https://docs.docker.com/engine/install/) and its Compose plugin, `sudo`, and
a registry such as `ghcr.io`. The example is called `my-app` and listens on port 8080 in the container. On Windows, run the scripts for
the image in Git Bash.

![The container comes from the registry and runs as compose.yaml says. It writes to a volume. Every night, one job copies the volume to /var/backups/my-app, and a second one takes the copies to another place](../diagrams/by-hand-docker.png)

## 1 Build the image

On your computer, get the toolkit, copy the [Dockerfile for your language](../../docker/README.md) next to your code, and change the lines
marked with `CHANGE`. Then build, check and publish it:

```text
git clone https://github.com/NemesLaszlo/production-toolkit.git
cd production-toolkit
cp docker/node/{Dockerfile,.dockerignore} ~/my-app/
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app
docker login ghcr.io
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app --scan --push --first-push
```

What each of these does: [Docker image](../deploy/docker-image.md#2-copy-the-dockerfile-into-your-application), steps 2 to 4. An image from
somebody else: `./docker/check.sh IMAGE:VERSION --port 80 --health /` tells whether it runs with few rights.

## 2 Prepare the server

The toolkit, a folder for the application, and a file for the passwords that only root can read:

```bash
sudo git clone https://github.com/NemesLaszlo/production-toolkit.git /opt/production-toolkit
sudo mkdir -p /opt/my-app
sudo touch /opt/my-app/my-app.env
sudo chmod 600 /opt/my-app/my-app.env
sudoedit /opt/my-app/my-app.env          # one NAME=value in each line
```

Compose reads `$` and `#` in a value as something special. Put such a value into single quotes: `PASSWORD='pa$word'`.

For a private registry, sign in as root, with a token that may only read: `sudo docker login ghcr.io`.

| File in `by-hand/docker` | What it does | Step |
|---|---|---|
| [`compose.yaml`](../../by-hand/docker/compose.yaml) | Tells Docker how to run your image, with few rights | 3 |
| [`update.sh`](../../by-hand/docker/update.sh) | Starts another version, and goes back when it does not get healthy | 5 |
| [`backup.sh`](../../by-hand/docker/backup.sh), [`my-app-backup.service`](../../by-hand/docker/my-app-backup.service), [`.timer`](../../by-hand/docker/my-app-backup.timer) | A copy of the volume every night | 6 |
| [`restore.sh`](../../by-hand/docker/restore.sh) | Puts a copy back | 6 |
| [`my-app-offsite.service`](../../by-hand/docker/my-app-offsite.service), [`.timer`](../../by-hand/docker/my-app-offsite.timer) | Takes the copies to another place, encrypted | 7 |
| [`production-check.sh`](../../by-hand/linux/production-check.sh) in `by-hand/linux` | Shows what is still missing for production | 8 |

Your application has another name, such as `shop`? Write it in the place of `my-app` in every command, and copy the files like this:
`sed 's/my-app/shop/g' FILE | sudo tee TARGET`.

## 3 Copy the Compose file, and change it

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/docker/compose.yaml /opt/my-app/
sudoedit /opt/my-app/compose.yaml
```

Four places depend on your application. They are marked with `CHANGE`: the image, the port, the settings, and the folder with the data.
The rest can stay: no rights of root, no writing outside of that folder, and a limit for memory and for the log.
[What each line does](../hardening.md#containers)

A database becomes a second service in the same file. A complete one, with a password from a file and a check that it is ready:
[`examples/production`](../../examples/production/compose.yaml).

## 4 Start it

```bash
cd /opt/my-app
sudo docker compose config --quiet                              # prints nothing when the file is fine
sudo docker compose up --detach --wait --wait-timeout 60        # waits until the health check is content
sudo systemctl enable docker                                    # Docker itself starts with the server
```

**It worked when** the first command says `Up` and `healthy`, and the second one answers:

```bash
sudo docker compose ps
curl --silent --fail --retry 30 --retry-delay 1 --retry-all-errors http://127.0.0.1:8080/health && echo "It answers."
```

Its log: `sudo docker compose logs --follow`. After a change of `compose.yaml` or `my-app.env`, run the `up` line again.

## 5 Update, and go back

Build and publish the next version as in step 1, without `--first-push`. Then, on the server:

```bash
sudo /opt/production-toolkit/by-hand/docker/update.sh /opt/my-app ghcr.io/me/my-app:1.1.0
```

It downloads the image while the old version still runs, writes the version into `compose.yaml`, and waits until the new container is
healthy. When it does not get healthy within a minute, it shows the log and starts the old version again. This needs an image with a
`HEALTHCHECK`, as those of step 1 have. Without one, Docker is content as soon as the container runs.

To go back later, run the same line with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do). Old images fill the disk. This removes all on
the server that no container uses and that were built more than 30 days ago: `sudo docker image prune --all --filter until=720h`.

## 6 A backup every night

`backup.sh` writes the files of the volume into `/var/backups/my-app` and keeps them for 14 days. The timer starts it at 3 in the morning:

```bash
sudo install -m 755 /opt/production-toolkit/by-hand/docker/backup.sh /opt/my-app/
sudo install -m 644 /opt/production-toolkit/by-hand/docker/my-app-backup.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now my-app-backup.timer
sudo systemctl start my-app-backup                # a run right now
sudo ls -l /var/backups/my-app
```

**This is only half of a backup.** It is on the same server, and it is lost together with it. The other half is step 7. A database that
writes at this moment cannot be copied as files: [let it write a dump first](../production/docker.md#6-backup).

Try the way back once, now. This takes the newest file. What is in the volume before is kept in an archive next to it,
which nothing deletes:

```bash
file=$(sudo ls /var/backups/my-app | grep '^data-.*gz$' | tail -n 1)
sudo /opt/production-toolkit/by-hand/docker/restore.sh /opt/my-app my-app_data "/var/backups/my-app/$file"
```

## 7 The copy in another place

[restic](https://restic.net) encrypts the copies, `compose.yaml` and the passwords, and sends them to a storage that does not belong to this server. The
[example](../../examples/files-backup/restic.env.example) shows what to write into `restic.env` for each kind of storage. Write the values without
quotes:

```bash
sudo apt-get install -y restic                    # RHEL family: sudo dnf install -y epel-release, then restic with dnf
sudo mkdir -p /etc/my-app-offsite
sudo chmod 700 /etc/my-app-offsite
sudo touch /etc/my-app-offsite/restic.env
sudo chmod 600 /etc/my-app-offsite/restic.env
sudoedit /etc/my-app-offsite/restic.env
```

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/docker/my-app-offsite.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now my-app-offsite.timer
sudo systemd-run --wait --pipe --collect -p EnvironmentFile=/etc/my-app-offsite/restic.env /usr/bin/restic init      # only once
sudo systemctl start my-app-offsite               # a run right now
```

**It worked when** `systemctl status my-app-offsite` says `status=0/SUCCESS`. Keep a copy of `restic.env` somewhere else: without its password, nobody
can read the backup.

## 8 HTTPS, and then go live

Until now, only the server itself reaches the application. Two pages are left:

1. **HTTPS**, with [nginx](https.md), or with [Apache](https-apache.md) when it already runs on this server.
2. **[Go live on Linux](go-live-linux.md)**: a safe server, a message when it is down, the restore of the backup, and `production-check.sh`, which
   shows what is still missing.

Whoever is in the group `docker` controls the whole server, and can read the passwords with `docker inspect`. Leave that group empty, and use
`sudo`. [What each protection does](../hardening.md#containers)

## 9 Remove it

The data stays in the volume `my-app_data`, its copies in `/var/backups/my-app`, and the passwords in `/opt/my-app` and
`/etc/my-app-offsite`:

```bash
sudo systemctl disable --now my-app-backup.timer my-app-offsite.timer      # when you did the steps 6 and 7
sudo rm -f /etc/systemd/system/my-app-backup.* /etc/systemd/system/my-app-offsite.*
sudo systemctl daemon-reload
cd /opt/my-app
sudo docker compose down
```

When you are sure that nobody needs the data: `sudo docker volume rm my-app_data`. This cannot be undone.

## When it does not start

`sudo docker compose logs` shows why.

| You see | Do this |
|---|---|
| "Read-only file system" | The application writes somewhere else. For files that may get lost, add the folder: `tmpfs: [/tmp, "/run:mode=1777"]`. For files that must stay, a volume |
| "Permission denied" in `/data` | The folder in the image has to belong to the user of the image. The [Dockerfiles](../../docker/README.md) prepare it |
| "Permission denied" on port 80 | Let the application listen on 8080 |
| `container my-app-app-1 is unhealthy` | `sudo docker inspect -f '{{json .State.Health.Log}}' my-app-app-1` shows what the health check saw |
| `curl` does not answer, although it runs | In the container, the application has to listen on `0.0.0.0`, not on `localhost` |
| `denied` or `unauthorized` | Root has to be signed in to the registry, and not only you |
| `port is already allocated` | Another program uses it. Take another number in front of the second colon: `127.0.0.1:8081:8080` |
