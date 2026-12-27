# Docker and Docker Compose

`TYPE=docker` runs one container, `TYPE=compose` a project. systemd or Task Scheduler starts it, starts it again and
collects its output, on Linux in the journal.

To turn an application into an image and run it, follow [Docker image](deploy/docker-image.md). For an application with its database, from the first file to the restored backup, follow [Production with
Docker](production/docker.md).

## Why not simply `--restart always`

That is often enough, see [Which way to run it](choosing.md#when-you-do-not-need-this-toolkit). With the toolkit:

- The new image is downloaded **before** the old container stops, and a failed update brings the old container back.
- The container is one more service: same commands, same log, other services can depend on it.
- Changing a port or a variable means editing a file and installing again. With `docker run`, somebody has to remember
  the last command line.

Two managers fight over a container, so `--restart` is refused as a `DOCKER_OPTION`. In a Compose file, `restart:` may stay
for the single containers. The project ends, and is started again as a whole, when all its containers have ended.

## The container is disposable

![A stop removes the container. A volume and a folder of the host stay, everything else in the container is lost](diagrams/docker-data.png)

It is removed after every stop and created from the image at every start. Whatever must survive belongs in a volume:

```ini
VOLUME=my-app-data:/data                          # a volume that Docker manages
VOLUME=./settings.json:/app/settings.json:ro      # a file next to service.conf, read-only
```

- **A file that does not exist becomes a folder.** Docker creates a missing host path as an empty folder, and the
  application then fails with something like "is a directory". The installer refuses a path that does not exist.
- **A folder on the host has the rights of the host.** An image that does not run as root cannot write to a folder that
  belongs to root: "permission denied". Take a named volume, which gets the rights that the image prepared, or change
  the owner of the folder to the number that `docker run --rm --entrypoint id <image>` prints.
- **Be careful with `docker volume prune --all`.** It deletes every volume that no container uses, and a stopped service
  has no container.

## Ports

![With 8080:80 the port is open to the network, past ufw. With 127.0.0.1:8080:80 only the server itself reaches it](diagrams/docker-ports.png)

`PORT=8080:80` opens the port to the whole network. Docker writes its own firewall rules, which come before those of ufw,
so the port is open **even when ufw blocks it**. Write `PORT=127.0.0.1:8080:80` and put a [reverse
proxy](reverse-proxy.md) in front.

## Memory

A container without a limit can use all the memory of the host. The kernel then ends some process, not necessarily the
guilty one. `DOCKER_OPTION=--memory=1g` limits the damage to this container.

## Logs

The output goes to the journal, or to `service.log` on Windows. Docker keeps a second copy for `docker logs`. The toolkit
starts containers with the log driver `local`, which keeps 100 MB at most. The default driver of Docker, `json-file`, never
deletes anything, and has filled many disks. For a Compose project, set it in the file:

```yaml
services:
  app:
    logging: { driver: local }
```

or for every container on the host in `/etc/docker/daemon.json`: `{ "log-driver": "local" }`.

## Compose

- `NAME` is the name of the project, so its volumes are called `<name>_<volume>`. Changing `NAME` starts with empty
  volumes; the old ones stay on the disk.
- Images with a `build:` are built at the first start. Build them before the update, `docker compose build`, otherwise
  the service is down while they build, or runs into `HEALTH_TIMEOUT`.
- The service runs with a copy of the Compose file, see [service.conf](configuration.md#typecompose).
- Start the containers in the right order with `depends_on` and `condition: service_healthy`. See
  [`examples/compose`](../examples/compose/compose.yaml).
- Without a `HEALTH_URL`, the installer only sees that the project keeps running, not that the application in it works.

## An image that fits

[`docker/`](../docker/README.md) has a Dockerfile for .NET, Node.js, Python, Java and static sites, and `docker/check.sh` tells
of any image whether it fits. How to do each of these in your code: [Prepare your application](prepare-app.md). These points matter:

- **It handles SIGTERM.** Write `ENTRYPOINT ["my-app"]`, not `ENTRYPOINT my-app`: the second form puts a shell in between
  that does not pass the signal on, and every stop takes the full `STOP_TIMEOUT`. In a start script, call the
  application with `exec`. When the application starts child processes, add `DOCKER_OPTION=--init`.
- **It has a `HEALTHCHECK`,** a command in the image that asks [the address `/health`](prepare-app.md#1-an-address-that-says-whether-it-works) again
  and again. The installer waits for "healthy". Docker only marks a container as "unhealthy", and does not start it again.
- **It runs as a user**, not as root, and owns its data folder. For `TYPE=docker`, the installer prints a note
  when the image starts as root with all its rights, on Windows as `ContainerAdministrator`. More settings that keep
  a container small, and why: [Hardening](hardening.md#containers).
- **It writes to stdout**, not to files in the container.
- **Its tags do not move.** See [Versions](operations.md#versions).
