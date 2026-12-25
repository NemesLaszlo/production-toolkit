# service.conf

One file describes one service. The same file works on Linux and Windows. Start with
[`service.conf.example`](../service.conf.example), or copy one of the [examples](../examples).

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
| `TYPE` | required | `program`, `docker` or `compose` |
| `DESCRIPTION` | the name | Shown by `systemctl status` and Task Scheduler. It must not end with a backslash |
| `ENV_FILE` | | A file with `NAME=value` lines for secrets. For `compose` it fills in the `${NAME}` in the Compose file. See [Security](security.md#secrets) |
| `STOP_TIMEOUT` | `30` | Seconds the application gets to shut down before it is ended. Not for native services on Windows |
| `RESTART_DELAY` | `5` | Seconds before it is started again after it ended |
| `NO_RESTART_EXIT_CODE` | `78` | The exit code that means "my configuration is wrong, do not try again". Not for native services on Windows |
| `HEALTH_URL` | | The installer waits until this address answers without an error |
| `HEALTH_TIMEOUT` | `60` | Seconds it waits for the application to become ready |

## TYPE=program

| Key | Default | |
|---|---|---|
| `COMMAND` | required | The program. A name without a slash is looked up in the PATH of the system, not in yours. On Windows it must be an `.exe` |
| `ARGUMENT` **+** | | One argument |
| `ENV` **+** | | `NAME=value` |
| `WRITABLE_PATH` **+** | | A folder that the service may write to. It is created, and must not contain the program |
| `ACCOUNT` | see below | The account the service runs as |
| `HARDENING` | `yes` | Linux: the sandbox of systemd, [setting by setting](hardening.md#programs-on-linux). `no` switches it off |
| `ALLOW_LOW_PORTS` | `no` | Linux: `yes` lets the program use ports below 1024 without root |
| `NATIVE_SERVICE` | `no` | `yes` when the program was written as a service. Linux: it reports its start with `sd_notify`. Windows: it speaks the protocol of Windows services, see [Windows](windows.md#native-services) |

Without `ACCOUNT`, Linux creates a system account with the name of the service, and Windows uses `LOCAL SERVICE`, or
`NT SERVICE\<name>` for a native service.

## TYPE=docker

| Key | Default | |
|---|---|---|
| `IMAGE` | required | With a version. See [why not `latest`](operations.md#versions) |
| `ARGUMENT` **+** | | One argument for the image |
| `PORT` **+** | | `127.0.0.1:8080:80`. Without an address the port is open to the network, [past most firewalls](docker.md#ports) |
| `VOLUME` **+** | | `volume-name:/path` or `./file:/path:ro`. A path on the host must exist |
| `ENV` **+** | | `NAME=value` |
| `DOCKER_OPTION` **+** | | Any other option of `docker run`, option and value in one line: `--memory=1g` |
| `HARDENING` | `yes` | Adds `no-new-privileges`. `no` for an image that needs `sudo` or setuid programs |

## TYPE=compose

| Key | Default | |
|---|---|---|
| `COMPOSE_FILE` | `compose.yaml` | Everything else is in this file |

The service runs with a copy of the file, made by the installer. An edit has no effect until you install again, and a failed
update brings the old copy back. Files that it includes, `ENV_FILE` and a file named `.env` are not copied.

## Jobs

`SCHEDULE` turns a program or a container into a [job](scheduled-jobs.md) that runs at set times.

| Key | Default | |
|---|---|---|
| `SCHEDULE` | | `daily 03:00`, `weekly Mon,Thu 03:00`, `every 15m` (1 to 999 minutes) or `every 6h` (1 to 99 hours) |
| `JOB_TIMEOUT` | none | Minutes after which a run is stopped |

## See the result first

```bash
./linux/install.sh --config service.conf --print      # the systemd units
```

```powershell
.\windows\install.ps1 -Config service.conf -Print     # the resolved settings
```

Neither needs special rights or changes anything. `--check` and `-Check` go one step further: they run every check of the
installation, and stop before the first change.
