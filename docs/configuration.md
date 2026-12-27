# service.conf

One file describes one service. The same file works on Linux and Windows. `toolkit.sh new my-app`, or `toolkit.ps1 new my-app`, writes
one for your application, with an explanation of every line: [Deploy your first app](first-app.md). You can also start with
[`service.conf.example`](../service.conf.example), or copy one of the [examples](../examples).

**New here?** You need about nine lines, and [this table](scripts.md#what-one-line-in-serviceconf-becomes) shows what each of them becomes on the server. The
rest of this page is for looking things up.

```ini
# A comment
NAME=my-app
TYPE=program
COMMAND=./my-app
ARGUMENT=--greeting
ARGUMENT=Hello "World", 100% $HOME
```

![Keys with LINUX_ or WINDOWS_ in front only count on that platform](diagrams/configuration.png)

## Rules

- One `KEY=value` in each line. Everything after the first `=` is the value, exactly as it stands: quotes, `$` and `%`
  have no meaning, and nothing is executed. A comment has a line of its own.
- Keys marked with **+** can be repeated, one value in each line.
- A relative path starts at the folder of `service.conf`, wherever you call the installer from.
- `LINUX_` or `WINDOWS_` in front of a key sets it for that platform only, and replaces the key without the prefix. For a
  repeatable key it replaces the whole list.
- An unknown key, a key that is set twice and a key that has no effect for the type are errors. A typing error never
  turns into a silent default.

## Keys for every type

| Key | Default | |
|---|---|---|
| `NAME` | required | 1 to 31 lower-case letters, digits or hyphens, starting with a letter |
| `TYPE` | required | `program`, `docker`, `compose`, or on Windows `iis` |
| `DESCRIPTION` | the name | Shown by `systemctl status` and Task Scheduler. It must not end with a backslash |
| `ENV_FILE` | | A file with `NAME=value` lines for secrets. For `compose` it fills in the `${NAME}` in the Compose file. See [Security](security.md#secrets) |
| `STOP_TIMEOUT` | `30` | Seconds the application gets to [shut down](prepare-app.md#6-it-stops-when-it-is-told-to) before it is ended. Not for native services on Windows |
| `RESTART_DELAY` | `5` | Seconds before it is started again after it ended. Not for `iis` |
| `NO_RESTART_EXIT_CODE` | `78` | The exit code that means "my configuration is wrong, do not try again". Not for native services on Windows, and not for `iis` |
| `HEALTH_URL` | | The installer asks this address every second, and waits until it answers with a status code below 400. [How to make such an address](prepare-app.md#1-an-address-that-says-whether-it-works) |
| `HEALTH_TIMEOUT` | `60` | Seconds it waits for the application to become ready |

## TYPE=program

| Key | Default | |
|---|---|---|
| `COMMAND` | required | The program. A name without a slash is looked up in the PATH of the system, not in yours. On Windows it must be an `.exe` |
| `ARGUMENT` **+** | | One argument |
| `WORKING_FOLDER` | the folder of `service.conf` | Where the program starts. `dotnet`, `node`, `python` and `java` look for their files there. Not for native services on Windows |
| `ENV` **+** | | `NAME=value` |
| `WRITABLE_PATH` **+** | | A folder that the service may write to. It is created, and must not contain the program. The application learns its place from a line such as `ENV=DATA_FOLDER=/opt/my-app/data`, which `new` writes when you name a data folder. [Why one folder](prepare-app.md#5-data-goes-into-one-folder) |
| `ACCOUNT` | see below | The account the service runs as |
| `HARDENING` | `yes` | Linux: the sandbox of systemd, [setting by setting](hardening.md#programs-on-linux). `no` switches it off |
| `ALLOW_LOW_PORTS` | `no` | Linux: `yes` lets the program use ports below 1024 without root |
| `NATIVE_SERVICE` | `no` | `yes` when the program was written as a service. Linux: it reports its start with `sd_notify`. Windows: it speaks the protocol of Windows services, see [Windows](windows.md#native-services) |

Without `ACCOUNT`, each service gets an account of its own. Linux creates a system account with the name of the service, and Windows a local account with
this name, or `NT SERVICE\<name>` for a native service. [Accounts on Windows](windows.md#accounts)

## TYPE=docker

| Key | Default | |
|---|---|---|
| `IMAGE` | required | With a version. See [why not `latest`](operations.md#versions) |
| `ARGUMENT` **+** | | One argument for the image |
| `PORT` **+** | | `127.0.0.1:8080:80` has three parts: the address on which this server listens, the port on this server, and the port on which the application listens in the container. `127.0.0.1` means that only this server can reach it. Without the address, the port is open to the network, [past most firewalls](docker.md#ports) |
| `VOLUME` **+** | | `my-app-data:/data` keeps the folder `/data` of the container in a Docker volume, so that it survives an update. `./settings.json:/app/settings.json:ro` shows a file or a folder of this server in the container. `ro` means that the container can only read it. It has to exist |
| `ENV` **+** | | `NAME=value` |
| `DOCKER_OPTION` **+** | | Any other option of `docker run`, option and value in one line: `--memory=1g` |
| `HARDENING` | `yes` | Adds `no-new-privileges`. `no` for an image that needs `sudo` or setuid programs |

## TYPE=compose

| Key | Default | |
|---|---|---|
| `COMPOSE_FILE` | `compose.yaml` | Everything else is in this file |

The service runs with a copy of the file, made by the installer. An edit has no effect until you install again, and a failed
update brings the old copy back. Files that it includes, `ENV_FILE` and a file named `.env` are not copied.

## TYPE=iis

Windows only: IIS runs the web application itself. See [Windows with IIS](deploy/iis.md).

| Key | Default | |
|---|---|---|
| `SITE_FOLDER` | required | The folder that IIS serves: what `dotnet publish` wrote, or files. It must not contain `service.conf`, `ENV_FILE` or a `WRITABLE_PATH` |
| `HOST_NAME` | required | The name in the address, such as `app.example.com` |
| `CERTIFICATE` | | The thumbprint of a certificate in `Cert:\LocalMachine\My`. With it, the site uses HTTPS. Without it, plain HTTP |
| `ENV` **+** | | `NAME=value` |
| `WRITABLE_PATH` **+** | | A folder that the application may write to, next to `SITE_FOLDER` |
| `ACCOUNT` | `IIS AppPool\<name>` | Only a managed service account, `DOMAIN\name$` |

`HEALTH_URL` has to start with `https://` or `http://` and `HOST_NAME`. `RESTART_DELAY` and `NO_RESTART_EXIT_CODE` cannot be used, because IIS
decides about restarts.

## Jobs

`SCHEDULE` turns a program or a container into a [job](scheduled-jobs.md) that runs at set times.

| Key | Default | |
|---|---|---|
| `SCHEDULE` | | `daily 03:00`, `weekly Mon,Thu 03:00`, `every 15m` (1 to 999 minutes) or `every 6h` (1 to 99 hours) |
| `JOB_TIMEOUT` | none | Minutes after which a run is stopped |

## See the result first

```bash
sudo ./toolkit.sh show my-app      # the systemd units
```

```powershell
.\toolkit.ps1 show my-app     # the resolved settings
```

Neither changes anything. `check my-app` goes one step further: it runs every check of the installation, and
stops before the first change. Only a missing image is downloaded.
