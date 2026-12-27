# Operations

What it takes to run a service for years: updates, the way back, logs, backups, monitoring. Most of it applies to any
service, with or without this toolkit.

## Update

```bash
sudo ./toolkit.sh update my-app 1.1.0        # Windows: .\toolkit.ps1 update my-app 1.1.0
```

This writes the version into `service.conf`, or into the Compose file, and installs. A version is made of letters, digits, `.`, `_` and `-`,
and has at least one digit: `1.4.0`, `v1.4.0`, `1355`. When a Compose file names several images, say which one:
`update my-app 1.1.0 --image ghcr.io/me/my-app`. For any other change, edit `service.conf` and run `install my-app`.

![What the installer does](diagrams/install.png)

![An update: the checks run while the old version still works. Then the versions are exchanged. When the new one does not answer, the old one is started again](diagrams/update.png)

The order is the point. The new image is downloaded, the Compose file checked and the rights examined **while the old
version still serves its users**. The service is down only from the stop of the old version to the start of the new one.

The new version counts as working when

- `HEALTH_URL` answers without an error, or
- the `HEALTHCHECK` of the Docker image says "healthy" and `HEALTH_URL` answers, when both exist, or
- without either: it ran for five seconds without a crash. That only finds the worst mistakes, so set a `HEALTH_URL`.

Otherwise the previous version is put back and started, and the exit code is 1. It is 0 when the new version runs, and 2 when a check failed and
nothing was changed.

"Without an error" means a status code below 400. The address is asked once a second, for `HEALTH_TIMEOUT` seconds at most. A redirect is followed, so
an address that leads to a sign-in page counts as an answer, also when the application behind it does not work. For IIS, the installer refuses such an
address. [An address that says whether it works](prepare-app.md#1-an-address-that-says-whether-it-works) shows how to make a better one.

From a pipeline, [`pipeline/deploy.sh`](../pipeline/deploy.sh) and [`deploy.ps1`](../pipeline/deploy.ps1) do both steps, and
accept nothing but a version: they call the same script as `update`. The [Linux](production/linux.md#10-update-from-a-pipeline) and
[Windows](production/windows.md#10-update-from-a-pipeline) guides show how to connect them. For several servers,
[`rollout.sh`](../pipeline/rollout.sh) calls one after the other: [Several servers](production/several-servers.md).

## What a rollback cannot do

The toolkit puts the previous **settings** back: image, arguments, variables, port. It does not touch data.

When the new version has already changed the database, the old one may not be able to read it. Two habits help:

- Make a backup right before an update that changes the database.
- Change the database in steps that the old version can live with: add a column in one version, stop using the old one in
  the next, delete it in a third.

To go back later, name the old version: `sudo ./toolkit.sh update my-app 1.0.0`. `history my-app` shows which ones ran.

## Versions

![service.conf names one of several folders below releases, and the data has a folder of its own](diagrams/releases.png)

**Always name a version, never `latest`.** With `IMAGE=my-app:latest`, nobody can say which version runs, two servers
with the same settings run different ones, and going back is impossible: the old settings also say `latest`. The toolkit
also downloads an image only when it is not on the computer yet, so a tag that was moved is not noticed.

To rule out that a tag is moved, name the digest: `IMAGE=nginx/nginx-unprivileged:1.31-alpine@sha256:...`

**For a program, give each version a folder of its own.** The rollback brings back the settings, not files that were
overwritten:

```text
/opt/my-app/service.conf        COMMAND=./releases/1.4.0/my-app, or WORKING_FOLDER=./releases/1.4.0
/opt/my-app/releases/1.3.2/
/opt/my-app/releases/1.4.0/
/opt/my-app/data/               WRITABLE_PATH=./data
```

An update means: unpack `1.4.0` next to the old version, then `update my-app 1.4.0`. On Windows this is the only way
anyway, since a running `.exe` cannot be overwritten.

## An application that fits

A service is easy to run when the application plays along. [Prepare your application](prepare-app.md) explains each of these points with code for
Node.js, Python, .NET and Java:

![Two questions to your application. An update, your monitoring and Kubernetes ask /health/ready: can you work for a user now? It answers 200 with the database, and 503 without. Kubernetes and Docker ask /health: do you run? It answers 200 as soon as the program runs. Without a good answer, an update starts the old version again, the monitoring sends you a message, Kubernetes sends no users to a copy that is not ready and starts one again that does not run, and Docker marks the container as unhealthy](diagrams/health-check.png)

| It should | Because |
|---|---|
| Stop on SIGTERM, on Windows on Ctrl+C, within `STOP_TIMEOUT` | Otherwise it is cut off in the middle of its work, at every update |
| Write its log to stdout | The journal, Docker and `service.log` collect it, rotate it and delete old entries |
| End with exit code 78 when its configuration is wrong | Trying again every five seconds cannot help, and buries the message. 78 is `EX_CONFIG` in the old list `sysexits.h` |
| End, and not hang, when it cannot go on | Then it is started again |
| Wait for its database at the start | After a reboot, everything starts at once |
| Offer an address such as `/health` | So that the installer, the proxy and the monitoring can ask |

Two addresses are better than one: "I am alive" without looking at anything else, and "I am ready", which also asks the
database. Whatever **restarts** the application must only ask the first one. Otherwise a short database failure restarts
every copy of the application at the worst moment.

## Logs

| | Where | Size |
|---|---|---|
| Linux | `journalctl -u my-app` | At most 4 GB for all services, or 10 % of the disk |
| Windows | `C:\Program Files\production-toolkit\my-app\logs` | 60 MB |
| Native Windows service | The event log, if the program writes there | |

Some distributions keep the journal only in memory, and it is gone after a reboot, exactly when you want to know why.
This keeps it: `sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald`.

## Backups

Neither the installer nor the uninstaller deletes data. They do not back it up either. What to save:

- `service.conf` and `ENV_FILE`. The first belongs in Git, the second in a password manager.
- each `WRITABLE_PATH`, and `/var/lib/<name>`
- the Docker volumes

![A job writes a dump and checks it, a second job copies it, encrypted, to another place](diagrams/backup.png)

| Example | |
|---|---|
| [`examples/files-backup`](../examples/files-backup/service.conf) | Files, encrypted, to another place. Linux and Windows |
| [`examples/production`](../examples/production) | A PostgreSQL database, and the copy in another place |
| [`examples/job`](../examples/job/service.conf) | The smallest one: a Docker volume, to a folder on the same computer |

A backup counts when somebody has restored it. The [production guides](production/README.md) have the commands.

## What is still missing

`sudo ./toolkit.sh audit my-app`, on Windows `.\toolkit.ps1 audit my-app`, looks at the service and at the server, and changes nothing:

```text
  ok    http://127.0.0.1:8080/health answers
  FIX   Other users can read /opt/my-app/my-app.env
        Run: sudo chmod 600 "/opt/my-app/my-app.env"
  LOOK  A backup was restored, and the application worked with it
```

`FIX` should be repaired, and the line below says how. `LOOK` is what a script cannot know. The exit code is 1 while something is left to
fix, so a job can run it every month. When a setting is loose on purpose, write the reason next to it in `service.conf`.

## Who changed what

`history my-app` lists every installation with the time, the version, the person and the result. On Linux the lines are in the journal, on
Windows in `C:\Program Files\production-toolkit\history.log`. Send them to the place where your other logs go when somebody has to
be able to check them years later.

## Monitoring

`Restart=always` hides problems: an application that crashes every hour seems to work. Watch these:

- **From outside:** does the address answer? A check that runs on the same server is silent when the server is down.
- **Restarts:** `systemctl show -p NRestarts --value my-app`, or `service.ps1 status my-app`
- **Disk space.** A full disk is the most frequent reason why everything stops at once.
- **The end of the certificate.**
- **Jobs that did not run,** see [Scheduled jobs](scheduled-jobs.md#what-to-know).

## Move to another server

1. Install Docker, or the runtime of the program, on the new server.
2. Copy the folder with `service.conf`, and the secrets.
3. Stop the service on the old server, then copy its data. For a volume:

   ```bash
   # On the old server: writes the files of the volume into data.tar.gz
   docker run --rm -v my-app-data:/from:ro -v "$PWD:/to" alpine tar -czf /to/data.tar.gz -C /from .
   # Copy data.tar.gz to the new server, for example with scp. There, in the folder with this file: creates the volume and fills it
   docker run --rm -v my-app-data:/to -v "$PWD:/from:ro" alpine tar -xzf /from/data.tar.gz -C /to
   ```

4. Install it on the new server: `sudo ./toolkit.sh install my-app`
