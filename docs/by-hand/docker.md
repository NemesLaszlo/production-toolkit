# Deploy with Docker

Your application becomes an image, and runs on a server with Docker Compose, step by step. For each step there is a ready file or a
small script in the toolkit: you copy it, change a few lines, and see what happens. About 50 minutes. Then come [HTTPS](https.md) and
[Go live on Linux](go-live-linux.md), and your application is ready for its users.

**Five words first.** An **image** is a package with your application and everything that it needs to run. A **container** is an image that runs. A
**registry** is a server that stores images, so that your server can download them. A **volume** is a folder that Docker manages, and that stays when a
container is replaced. **Docker Compose** reads one file, `compose.yaml`, and starts the containers that it describes.

There is also a shorter way, in which one file, `service.conf`, describes everything on the server and one command does all steps:
[Docker image with one command](../deploy/docker-image.md).

**You need** an application that is [prepared for a server](../prepare-app.md), Docker on your computer, a server with
[Docker](https://docs.docker.com/engine/install/) and its Compose plugin, `sudo`, and a registry such as `ghcr.io`. The example is called `my-app` and
listens on port 8080 in the container. On Windows, run the scripts for the image in Git Bash.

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

Three things in these commands are examples:

- **`docker/node`** is for Node.js. Take `docker/dotnet`, `docker/python`, `docker/java` or `docker/static` for yours.
- **`ghcr.io/me/my-app`** is the name of your image. `ghcr.io` is the registry of GitHub, and `me` is your user name there, in lower case.
- **`docker login`** asks for your user name and a password. GitHub wants a token in the place of the password: create a "personal access token
  (classic)" with the right `write:packages` in the settings of your account.

The Dockerfiles expect that your application [listens on port 8080](../prepare-app.md#3-it-listens-where-you-tell-it-to), and that it answers at
[`/health`](../prepare-app.md#1-an-address-that-says-whether-it-works). In a container it has to listen
on `0.0.0.0`, and the data belongs into `/data`. The Dockerfiles set `HOST` (Node.js, Java) and `DATA_FOLDER` for this, and the examples of that page read them.

It needs a setting to start, such as `DATABASE_URL`? Set the variable in your terminal, and add `--env DATABASE_URL` to the commands with `build.sh`,
which start the image to check it.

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

Write what your application reads, for example `DATABASE_URL=...`. It has no passwords? Leave the file empty, but keep it: Compose stops with an error
when it is missing.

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

Your application has another name, such as `shop`? Write it in the place of `my-app` in every command. The name is also inside of the files, so do not
copy them with `install` as below, but with `sed`, which replaces it on the way. In step 3, for example:

```text
sed 's/my-app/shop/g' /opt/production-toolkit/by-hand/docker/compose.yaml | sudo tee /opt/shop/compose.yaml
```

## 3 Copy the Compose file, and change it

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/docker/compose.yaml /opt/my-app/
sudoedit /opt/my-app/compose.yaml
```

Four places depend on your application. They are marked with `CHANGE`: the image, the port, the settings, and the folder with the data.

- **The port**, `"127.0.0.1:8080:8080"`, has three parts: who can reach it, the port on this server, and the port in the container. `127.0.0.1` means
  only this server. Do not leave it out: Docker opens the port to the network then, past the firewall `ufw`.
- **The data**, `data:/data`, connects the volume `data` with the folder `/data` in the container. Let your application
  [write its files there](../prepare-app.md#5-data-goes-into-one-folder). Everything that it writes elsewhere is lost at the next update.

The rest can stay: no rights of root, no writing outside of `/data` and `/tmp`, and a limit for memory and for the log.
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

**It worked when** the first command says `Up` and `healthy`, and the second one answers. `healthy` comes from the `HEALTHCHECK` in the image, which asks
[`/health`](../prepare-app.md#1-an-address-that-says-whether-it-works) from inside of the container. The second command asks from the server:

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

### In detail: update.sh

It writes the new version into the lines `image:` of this image, and changes nothing else in the file. Then it runs
`docker compose up --detach --wait --wait-timeout 60`. Compose sends `SIGTERM` to the old container, gives it the 30 seconds of `stop_grace_period`, and starts the new one. `--wait`
ends when the `HEALTHCHECK` says "healthy". When that does not happen, the script writes the old file back and starts it. A slow start needs more
seconds, as the third value: `update.sh /opt/my-app ghcr.io/me/my-app:1.1.0 180`.

The exit code is 0 when the new version runs, 1 when the old one is back, and 2 when nothing was changed. The database is not asked by `/health`, so
an update also succeeds when the database is away. To let it count, write `/health/ready` into the line `HEALTHCHECK` of your Dockerfile. Docker
itself only marks a container as unhealthy, and does not start it again.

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

The volume is called `my-app_data`: the name of the project in the first line of `compose.yaml`, and the name of the volume. `sudo docker volume ls`
lists all of them, and `sudo docker volume inspect my-app_data` shows where its files are. Do not change them there while the application runs.

## 7 The copy in another place

**You need a storage that is not on this server**, for example an S3 bucket of a cloud provider, with an access key for it. Create it first.
[restic](https://restic.net), the backup program, saves the copies of step 6, `compose.yaml` and the passwords, and encrypts everything before it
leaves the server. The commands below copy an example of its settings, `restic.env`, and open it. Fill in three things, without quotes: the address of
the storage, the access key, and a long password that you make up:

```bash
sudo apt-get install -y restic                    # RHEL family: sudo dnf install -y epel-release, then restic with dnf
sudo mkdir -p /etc/my-app-offsite
sudo chmod 700 /etc/my-app-offsite
sudo test -e /etc/my-app-offsite/restic.env ||      # an existing one stays as it is
  sudo install -m 600 /opt/production-toolkit/examples/files-backup/restic.env.example /etc/my-app-offsite/restic.env
sudoedit /etc/my-app-offsite/restic.env
```

Then start it. `restic init` prepares the empty storage. It is needed only once, and without it every backup fails:

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/docker/my-app-offsite.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now my-app-offsite.timer
sudo systemd-run --wait --pipe --collect -p EnvironmentFile=/etc/my-app-offsite/restic.env /usr/bin/restic init      # only once
sudo systemctl start my-app-offsite               # a run right now
```

The timer runs at night, after the copy of step 6. The last backup of each of the last 14 days stays, and one for each of the last 6 months.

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
| "Read-only file system" | The application writes somewhere else than into [its data folder](../prepare-app.md#5-data-goes-into-one-folder). For files that may get lost, add the folder: `tmpfs: [/tmp, "/run:mode=1777"]`. For files that must stay, a volume |
| "Permission denied" in `/data` | The folder in the image has to belong to the user of the image. The [Dockerfiles](../../docker/README.md) prepare it |
| "Permission denied" on port 80 | Let the application listen on 8080 |
| `container my-app-app-1 is unhealthy` | `sudo docker inspect -f '{{json .State.Health.Log}}' my-app-app-1` shows what the health check saw |
| `curl` does not answer, although it runs | In the container, the application has to [listen on `0.0.0.0`](../prepare-app.md#3-it-listens-where-you-tell-it-to), not on `localhost` or `127.0.0.1` |
| `denied` or `unauthorized` | Root has to be signed in to the registry, and not only you |
| `port is already allocated` | Another program uses it. Take another number in front of the second colon: `127.0.0.1:8081:8080` |
