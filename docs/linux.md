# Linux

Works on every distribution with systemd. Tested on Ubuntu 26.04 and 24.04, Debian 13, and Rocky Linux 10 and 9, which stand
for the RHEL family. `HEALTH_URL` needs `curl`.

**New here?** Follow [Linux service](deploy/linux-service.md), which leads from your program to a running service. This page is for
looking things up. For a whole server, from the firewall to the backup: [Production on a Linux server](production/linux.md).

## Commands

Run them in the folder of the toolkit, for example `/opt/production-toolkit`. `my-app` is the name of your application.

| Command | What happens |
|---|---|
| `sudo ./toolkit.sh new my-app` | Creates `/opt/my-app/service.conf` and a file for passwords. Asks what it needs to know, or takes it from [options](#create-the-settings-without-questions) |
| `sudo ./toolkit.sh check my-app` | Runs every check of the installation and changes no service. An image that is missing is downloaded, and stays |
| `sudo ./toolkit.sh install my-app` | Installs it, or applies a change of `service.conf` |
| `sudo ./toolkit.sh update my-app 1.1.0` | Writes the version into `service.conf`, or into the Compose file, and installs. When that fails, the file names the old version again |
| `sudo ./toolkit.sh audit my-app` | Shows what the service and the server still need for production, and changes nothing |
| `sudo ./toolkit.sh status` | All services. With a name, one of them; the exit code is 1 when it does not work, and 2 when only root can read its settings, so that its health address was not asked. Then run it with `sudo` |
| `sudo ./toolkit.sh logs my-app -f` | Follows the log. Without `-f`, the last 100 lines |
| `sudo ./toolkit.sh history my-app` | When which version was installed, by whom, and how it ended |
| `sudo ./toolkit.sh restart my-app` | Also `stop` and `start`. For a job, `start` runs it now |
| `sudo ./toolkit.sh show my-app` | Prints the systemd units that `install` would write |
| `sudo ./toolkit.sh uninstall my-app` | Removes the service and keeps its data |

The name leads to `/opt/my-app/service.conf`, or to the file from which the service was installed. When yours is in another place, give
the path in the place of the name: `sudo ./toolkit.sh install /srv/shop/service.conf`.

The exit code is 0 when the service runs, 1 when the new version did not come up and the old one was put back, and 2
when a check failed and nothing was changed. That is enough for a deployment script or a pipeline.

The toolkit is not needed afterwards. The installed unit does not refer to it, so an update of the toolkit does not
touch running services.

### Create the settings without questions

```bash
sudo ./toolkit.sh new my-app --image ghcr.io/me/my-app:1.2.3 --port 8080 --health /health --data /data
sudo ./toolkit.sh new my-app --program releases/1.0.0/my-app --port 8080 --health /health --data data
sudo ./toolkit.sh new my-app --compose --port 8080
```

| Option | |
|---|---|
| `--port 8080:80` | The port on this server, and the one of the application. One number is both, and `none` is for something that listens on no port |
| `--health /health` | The [address that answers when the application works](prepare-app.md#1-an-address-that-says-whether-it-works). `/` if it is not given, `none` for no check |
| `--data /data` | What has to survive an update. For an image a folder in the container, for a program the folder that it may write to |
| `--folder /srv/shop` | Another place than `/opt/my-app` |

### The scripts behind it

`toolkit.sh` finds the file for a name, and calls a script in [`linux/`](../linux): `new.sh`, `install.sh`, `update.sh`, `audit.sh` or
`uninstall.sh`. Each works on its own too, with the path of the file, and has `--help`:

```bash
sudo ./linux/install.sh --config /opt/my-app/service.conf --check
```

## Daily work

These are ordinary systemd services, so the usual commands work as well:

```bash
systemctl status my-app
sudo systemctl restart my-app
journalctl -u my-app -f                      # follow the log
journalctl -u my-app --since "1 hour ago"
systemctl list-timers my-app.timer           # the next run of a job
```

For a setting that `service.conf` does not have, use `sudo systemctl edit my-app`. systemd keeps such additions in a file
of its own, which the installer does not overwrite.

## What the installer sets up

![The installer writes a systemd unit. systemd runs the program in an account of its own, which can write only to its data](diagrams/linux.png)

For a program:

- a unit in `/etc/systemd/system/my-app.service`,
- a system account `my-app` without a login, unless you name one with `ACCOUNT`,
- the folder `/var/lib/my-app` for data. The program finds its path in the variable `STATE_DIRECTORY`,
- every `WRITABLE_PATH`, which then belongs to the account.

For Docker, the unit runs `docker run` in the foreground, so that systemd knows when the container ends and the output
lands in the journal. See [Docker](docker.md). A Compose file is copied to `/etc/production-toolkit/my-app.yaml`, and the
service runs with this copy.

What the sandbox around a program does, and how to loosen one part of it: [Hardening](hardening.md#programs-on-linux).

The service starts with the system. It is started again whenever it ends, after `RESTART_DELAY`, for as long as it takes:
the usual limit of systemd, which gives up after five quick failures, is off. The exception is exit code 78 (see
[Operations](operations.md#an-application-that-fits)).

**A stop** sends the signal `SIGTERM` to the program. When it still runs after `STOP_TIMEOUT` and 15 more seconds, systemd ends it with `SIGKILL`. For
a container, `docker stop` sends the signal, and Docker ends the container after `STOP_TIMEOUT`. The 15 seconds are there so that systemd does not
interrupt Docker.

**These commands show it on the server:**

```bash
systemctl cat my-app                                           # the unit, with your own additions
systemctl show my-app -p User,NRestarts,ExecMainStatus         # the account, restarts after a crash, the last exit code
systemd-analyze security my-app                                # each right that a program has
```

## Where to put the application

`/opt/my-app` is a good place: it belongs to root. The installer refuses a folder that other users can write to, because they could
then change what the service runs. A folder below `/home` usually fails for a different reason: the account of the service cannot
open it.

For a program (`TYPE=program`) whose folder has the name of the service, the first installation closes this folder: it then belongs to root and the
group of the account, with the mode `750`. Other users and other applications cannot read what is in it, and new versions below it are closed as well.
An update never changes these rights.

In these cases the folder stays open. The installer prints a `NOTE` with the reason and with what you can do, and `audit` prints the same later:

| The folder stays open when | What you can do |
|---|---|
| The program is not in the folder of `service.conf` | Move it there |
| The folder does not have the name of the service, so it can hold more than this application | Give the application a folder of its own, such as `/opt/my-app` |
| Something in the folder belongs to another user, who works there too | Give it to root, when that is no longer needed |
| nginx, Apache, Caddy or a service with another account names files in there | Move these files to a place of their own |
| `service.conf` names an `ACCOUNT`, and only you know what else uses it | Close it with the command from the `NOTE` |
| The disk does not allow it: it is read-only, or a network drive | Put the application on a disk of the server |

**Two services in one folder** work when they run with the same account: the second `service.conf` names the account of the first one in `ACCOUNT`.
With accounts of their own, each one needs a folder of its own, because the second account cannot open the closed folder. The check says so before
anything changes.

**The commands need `sudo` afterwards**, also `show` and `check`. Without it, they answer `Only root can open /opt/my-app. Run it with sudo.`

The unit in `/etc/systemd/system` is not in this folder, and every user can read it, with the values of `ENV`, `ARGUMENT` and `COMMAND`. Passwords
belong into `ENV_FILE`.

On the RHEL family, SELinux also decides by the folder. A program that was moved from `/home` keeps the label of a home
folder, and systemd may not run it. `sudo restorecon -R /opt/my-app` sets the right label.
