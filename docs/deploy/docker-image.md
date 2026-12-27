# Docker image

Your application becomes an image: built, checked and published on your computer or in a pipeline. Then it runs as a service on
a server, and an update that fails is taken back. About 20 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/docker.md).

An **image** is a package with your application and everything that it needs to run. A **container** is an image that runs. A **registry** is a server
that stores images.

**You need** an application that is [prepared for a server](../prepare-app.md), Docker on your computer, a server with Docker, and a registry such as
`ghcr.io`. The example is called `my-app` and listens on port 8080: use your own name and port. On Windows, run the scripts for the image in Git Bash.
On macOS, `brew install bash` first.

You have an image already? Check it as in [step 3](#3-build-and-check-it), and go on with [step 5](#5-run-it-on-a-server).

![Your code and a Dockerfile become an image with a version. It is checked and scanned, and published only when nothing is wrong. Then your server or cluster runs this version](../diagrams/image.png)

## 1 Get the toolkit

On your computer:

```bash
git clone https://github.com/NemesLaszlo/production-toolkit.git
cd production-toolkit
```

All commands below are run from this folder.

## 2 Copy the Dockerfile into your application

| Your application | Folder | What you change |
|---|---|---|
| ASP.NET Core | `docker/dotnet` | The name of the project, and of its `.dll` |
| Node.js | `docker/node` | The file that starts |
| Python with FastAPI, Flask or Django | `docker/python` | The module that starts |
| Java with Maven, such as Spring Boot | `docker/java` | Usually nothing |
| React, Vue, Angular, or a static site | `docker/static` | The folder that the build creates |

```bash
cp docker/node/{Dockerfile,.dockerignore} ~/my-app/       # static: nginx.conf too
```

This is the folder for Node.js. Take the one from the table for yours. Open the new `Dockerfile` and look for `CHANGE`. All of them listen on port 8080
and expect an address [`/health`](../prepare-app.md#1-an-address-that-says-whether-it-works) that answers without a sign-in.

In a container, the application has to [listen on `0.0.0.0`](../prepare-app.md#3-it-listens-where-you-tell-it-to), and the data
belongs into `/data`. The Dockerfiles set `HOST` (Node.js, Java) and `DATA_FOLDER` for this, and [the examples](../prepare-app.md#a-complete-example) read them.

## 3 Build and check it

```bash
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app
```

After the build, it starts the image the strict way, in a container that it removes again:

```text
== Checking it
ghcr.io/me/my-app:1.0.0
  ok   The tag 1.0.0 names a version
  ok   The image starts as the user 1000, not as root
  ok   It starts with a read-only file system and without special rights
  ok   It answers http://...:8080/health with 200 after 2 s
  ok   It ends on SIGTERM after 2.1 s, with exit code 0
  ...
Nothing to fix. ghcr.io/me/my-app:1.0.0 runs with the strict settings.
```

Each `FIX` says what to change. An application that needs a password or another address gets it here:
`--env DATABASE_PASSWORD` takes the value from your shell, `--health /api/version` names the address.

An image from somebody else: `./docker/check.sh IMAGE:VERSION --port 80 --health /`.

## 4 Publish it

`ghcr.io/me/my-app` is the name of your image. `ghcr.io` is the registry of GitHub, and `me` is your user name there, in lower case. `docker login`
asks for this name and a password. GitHub wants a token in the place of the password: create a "personal access token (classic)" with the right
`write:packages` in the settings of your account.

```bash
docker login ghcr.io
./docker/build.sh ghcr.io/me/my-app 1.0.0 --context ~/my-app --scan --push --first-push
```

`--first-push` is only for the very first version. Many registries answer "access denied" for a name that does not exist yet, and this
tells the script that the name is new. Leave it out from the second version on.

`--scan` looks for known security holes. When it finds a serious one that has an update already, nothing is published. A version
that is in the registry already is never replaced: take the next number.

## 5 Run it on a server

On the server, get the toolkit into `/opt/production-toolkit`, as in [Linux service](linux-service.md#1-get-the-toolkit). For
a private registry, sign in as root, because the service runs `docker` as root: `sudo docker login ghcr.io`, with a token that may
only read. Then:

```bash
sudo ./toolkit.sh new my-app --image ghcr.io/me/my-app:1.0.0 --port 8080 --health /health --data /data
```

- `--port 8080` is the port on this server and in the container. For two different ones: `--port 8081:80`, first the one of the server.
- `--health /health` is the address that is asked whether the application works.
- `--data /data` is the [folder in the container that has to survive an update](../prepare-app.md#5-data-goes-into-one-folder). It becomes a volume, a
  folder that Docker manages. Leave it out when there is none.

The result is `/opt/my-app/service.conf`. These are its lines without the comments:

```ini
NAME=my-app
DESCRIPTION=my-app
TYPE=docker
IMAGE=ghcr.io/me/my-app:1.0.0
PORT=127.0.0.1:8080:8080
VOLUME=my-app-data:/data
DOCKER_OPTION=--cap-drop=ALL
DOCKER_OPTION=--read-only
DOCKER_OPTION=--tmpfs=/tmp
DOCKER_OPTION=--memory=1g
DOCKER_OPTION=--pids-limit=500
ENV_FILE=./my-app.env
HEALTH_URL=http://127.0.0.1:8080/health
HEALTH_TIMEOUT=60
STOP_TIMEOUT=30
```

Settings go into more `ENV` lines, passwords into `/opt/my-app/my-app.env`, which only root can read. Every user of the server can read the values of
`ENV`. [All keys](../configuration.md)

```bash
sudo ./toolkit.sh check my-app           # changes no service
sudo ./toolkit.sh install my-app
```

**It worked when** `curl http://127.0.0.1:8080/health` on the server answers.

**In detail:** the installer waits until the `HEALTHCHECK` of the image says "healthy" and `HEALTH_URL` answers.
[Linux](../linux.md#what-the-installer-sets-up) explains what it sets up, [Docker](../docker.md) has volumes, ports and logs, and
[Hardening](../hardening.md#containers) has the reason for each `DOCKER_OPTION`.

On Windows it is `.\toolkit.ps1 new my-app -Image ghcr.io/me/my-app:1.0.0 -Port 8080 -Health /health -Data /data`. What kind of
containers Windows can run: [Windows](../windows.md).

### More than one container

With a database next to the application, write a Compose file and let the toolkit run it as one service:

```bash
sudo ./toolkit.sh new my-app --compose
```

[Production with Docker](../production/docker.md) goes through it with a real application, its database and its backup.

## 6 Update, and go back

Build and publish the next version, and name it on the server:

```bash
./docker/build.sh ghcr.io/me/my-app 1.1.0 --context ~/my-app --scan --push      # on your computer
sudo ./toolkit.sh update my-app 1.1.0                                           # on the server
```

The new image is downloaded while the old version still runs. When 1.1.0 does not answer, 1.0.0 runs again. To go back later:
`sudo ./toolkit.sh update my-app 1.0.0`. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

## 7 Make it ready for production

```bash
sudo ./toolkit.sh audit my-app
```

It prints what is fine, what to fix and how, and what only a person can tell. What is always left to do:

| Step | Guide |
|---|---|
| HTTPS. Until then, only the server itself reaches the application | [HTTPS with nginx](../by-hand/https.md), or [with Apache](../by-hand/https-apache.md) when it already runs on this server. Then come back to this list |
| Updates of the system, SSH, firewall | [A safe server](../production/linux.md#2-a-safe-server) |
| A backup of the volume in another place, restored once | [Production with Docker](../production/docker.md) |
| A message when it is down | [Monitoring](../production/linux.md#9-monitoring) |
| New versions of the base image | Let Dependabot or Renovate propose them, with the ecosystem `docker` |

## When it does not start

| You see | Do this |
|---|---|
| "Read-only file system" in the log | The application writes somewhere else than into [its data folder](../prepare-app.md#5-data-goes-into-one-folder). For files that may get lost: `DOCKER_OPTION=--tmpfs=/run:mode=1777`. For files that must stay, a `VOLUME` |
| "Permission denied" in `/data` | The folder has to belong to the user of the image. The Dockerfiles here prepare it. A folder of the server needs the number of that user: `sudo chown 1000 FOLDER` |
| "Permission denied" on port 80 | Let the application listen on 8080 |
| `The image starts as root` | Add `USER 1000` to the Dockerfile. For an image from somebody else, try `DOCKER_OPTION=--user=10001:10001` |
| `The registry does not say whether ... is there already: access denied` | The first version of a new name: add `--first-push`. Otherwise sign in with `docker login`, with an account that may also read |
| `could not be downloaded` | Does the version exist? Is root signed in to the registry, and not only you? |
| `did not answer within 60 seconds` | The application has to listen on `0.0.0.0` in the container, not on `localhost`. A slow start needs `HEALTH_TIMEOUT=180` |

Why each check is there: [`docker/`](../../docker/README.md). What else matters for containers: [Docker](../docker.md).
