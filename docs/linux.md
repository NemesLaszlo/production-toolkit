# Linux

Works on every distribution with systemd. Tested on Ubuntu 26.04 and 24.04, Debian 13, and Rocky Linux 10 and 9, which stand
for the RHEL family. `HEALTH_URL` needs `curl`.

This page describes the installer. For a whole server, from the firewall to the backup, follow
[Production on a Linux server](production/linux.md).

## Install a service

```bash
sudo mkdir -p /opt/my-app          # the application and its service.conf go here
sudo ./linux/install.sh --config /opt/my-app/service.conf
```

| Command | |
|---|---|
| `sudo ./linux/install.sh --config FILE` | Installs. Run it again after every change, also to update |
| `sudo ./linux/install.sh --config FILE --check` | Only checks |
| `./linux/install.sh --config FILE --print` | Shows the systemd units |
| `sudo ./linux/uninstall.sh --name my-app` | Removes the service and keeps its data |

The exit code is 0 when the service runs, 1 when the new version did not come up and the old one was put back, and 2
when a check failed and nothing was changed. That is enough for a deployment script or a pipeline.

The scripts are not needed afterwards. The installed unit does not refer to them, so an update of the toolkit does not
touch running services.

## Daily work

These are ordinary systemd services:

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
lands in the journal. See [Docker](docker.md). A Compose file is copied to `/etc/service-deployment-toolkit/my-app.yaml`, and the
service runs with this copy.

What the sandbox around a program does, and how to loosen one part of it: [Hardening](hardening.md#programs-on-linux).

The service starts with the system. It is started again whenever it ends, after `RESTART_DELAY`, for as long as it takes:
the usual limit of systemd, which gives up after five quick failures, is off. The exception is exit code 78 (see
[Operations](operations.md#an-application-that-fits)).

## Where to put the application

`/opt/my-app` is a good place: it belongs to root, and other accounts can read it. The installer refuses a folder that
other users can write to, because they could then change what the service runs. A folder below `/home` usually fails for
a different reason: the account of the service cannot open it.

On the RHEL family, SELinux also decides by the folder. A program that was moved from `/home` keeps the label of a home
folder, and systemd may not run it. `sudo restorecon -R /opt/my-app` sets the right label.
