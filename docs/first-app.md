# Deploy your first app

You have an application, and it should run on a server: start with it, come back after a crash, and survive an update that goes
wrong. Two questions lead you to the right page. Then follow that page from top to bottom.

**Before you begin:** is your application [prepared for a server](prepare-app.md)? The guides ask an address of it, `/health`, whether it works, and give
it its settings from outside. That page explains both, with code to copy.

This is what you have at the end, here on a Linux server. Three pages set it up. On the other platforms, some parts have other names:

![Users type app.example.com, and DNS turns the name into the address of your server. The firewall lets in ports 80 and 443, and SSH for you. nginx does HTTPS and passes the requests to your program on 127.0.0.1:8080, which systemd starts as its own user. The program uses a data folder and a database, and a backup job copies them every night to a place that is not on this server. Monitoring asks from outside, and writes to you. Three pages set this up: Deploy on Linux the program, its user, systemd, the data folder and the backup, HTTPS with nginx the name and the certificate, and Go live on Linux the firewall, the monitoring and the restore](diagrams/linux-way.png)

## 1 Where should it run, and how do you want to work?

There are two ways, and both end with the same kind of service. **Step by step:** you take a ready file or a small script for each step, and
see what happens. **With one command:** you describe the application in `service.conf`, and one command does all steps.

![Step by step, you take a ready file or a small script for each step. With one command, you describe the application in service.conf and the toolkit does all steps. Both ways end with the same kind of service](diagrams/two-ways.png)

**You have no server yet?** Rent a small virtual server from a hosting company or a cloud, with Ubuntu or Debian as its system. You sign in to it with
SSH, a protocol for an encrypted terminal on another computer. For that you need a pair of keys: `ssh-keygen -t ed25519` creates it on your
computer. Give the public one, the file `id_ed25519.pub`, to the company when you order the server. The other file stays with you. Then:

```text
ssh you@203.0.113.10          # your user name on the server, and its address
```

When a guide says "on the server", type the command there. For HTTPS, you also need a name such as `app.example.com`. You can begin without it.

| You have | Step by step | With one command |
|---|---|---|
| A Linux server, and a program (.NET, Node.js, Python, Java, Go, ...) | [Deploy on Linux](by-hand/linux.md) | [Linux service](deploy/linux-service.md) |
| A Docker image, or an application that should become one | [Deploy with Docker](by-hand/docker.md) | [Docker image](deploy/docker-image.md) |
| A Windows server with IIS, and an ASP.NET Core application or a site made of files | [Deploy to IIS](by-hand/iis.md) | [Windows with IIS](deploy/iis.md) |
| A Windows server, and any other program, also Node.js, Java and Python | [Deploy on Windows](by-hand/windows-service.md) | [Windows service](deploy/windows-service.md) |
| A Kubernetes cluster | [Deploy to Kubernetes](by-hand/kubernetes.md) | [Kubernetes](deploy/kubernetes.md), with a `values.yaml` |

**Not sure where?** One server and one application: take Docker on Linux. [Which way to run it](choosing.md) compares them.

**Not sure how?** For the first application, go step by step: afterwards you know what is on your server. With several applications or
servers, `service.conf` saves work. [Which script does what](scripts.md) shows both ways side by side.

### Your own account on the server

Some companies give you only the user `root`, who may do everything. The guides need an account of your own that may use `sudo`, which runs one
command as root. Later, [Go live on Linux](by-hand/go-live-linux.md) closes SSH for `root`. Do you sign in with a name such as `ubuntu` or `debian`?
Then you have this already. Otherwise, sign in with `ssh root@203.0.113.10`, and choose your name in the place of `you`:

```text
useradd --create-home --shell /bin/bash you
passwd you                                  # sudo asks for this password
usermod -aG sudo you                        # on Rocky, AlmaLinux and RHEL: wheel in the place of sudo
install -d -m 700 -o you -g you /home/you/.ssh
install -m 600 -o you -g you ~/.ssh/authorized_keys /home/you/.ssh/          # the new account accepts the same key
restorecon -R /home/you/.ssh                # only on Rocky, AlmaLinux and RHEL
```

Is there no `sudo` on this Debian? `apt-get install -y sudo` gets it. **It worked when** `ssh you@203.0.113.10` lets you in from a second window, and
`sudo whoami` prints `root` there. Leave the first window open until then.

## 2 What you do on every platform

| Step | What it is for |
|---|---|
| Copy the files into a folder with the version in its name, or build an image with a version | The old version stays, so you can go back |
| Write the settings, and put the passwords into a separate file | Only the administrator and your application get the passwords. The settings can be read by others on the server |
| Start it as a service | It comes back after a crash and after a restart of the server |
| Look whether it answers | A program can run and still show only errors, for example without its database. So each guide asks the [health check](prepare-app.md#1-an-address-that-says-whether-it-works), an address of your application |
| Put HTTPS in front | A reverse proxy, which is a web server such as nginx, takes the requests from the internet, does the encryption, and passes them to your application. Until then, only the server itself reaches it |
| Make a backup in another place, and restore it once | When the server is lost, a backup on the same server is lost too. Only a restore shows that the backup is complete |

The rest of this page is about the way with one command.

## With one command: the idea

Three things, on every server:

| | What it is |
|---|---|
| **A name** | You choose it once, such as `my-app`. Every command takes this name |
| **`service.conf`** | A small text file that says what runs and how. It is in the folder of your application, `/opt/my-app` on Linux and `C:\Program Files\my-app` on Windows |
| **The toolkit** | One command, `toolkit.sh` or `toolkit.ps1`. It reads `service.conf` and sets everything up with what the system already has: systemd, Task Scheduler, IIS |

On Kubernetes the file is called `values.yaml`, and the command `kubernetes/deploy.sh`. The steps are the same.

## The four commands

```bash
sudo ./toolkit.sh new my-app         # asks a few questions and writes service.conf
sudo ./toolkit.sh check my-app       # looks for problems and changes nothing
sudo ./toolkit.sh install my-app     # starts it, now and after every restart of the server
sudo ./toolkit.sh audit my-app       # shows what is still missing for production
```

On Windows it is `.\toolkit.ps1 new my-app`, in a PowerShell that was opened with "Run as administrator".

## What happens during `install`

![An update: the checks run while the old version still works. Then the versions are exchanged. When the new one does not answer, the old one is started again](diagrams/update.png)

1. **It checks everything first.** Is the file correct, is the program there, can nobody else change it, can the image be
   downloaded? When something is wrong, it says what, and how to repair it. Nothing has changed.
2. **It starts your application** with few rights: not as root or administrator, and able to write only where you allow it.
3. **It waits until the application answers** at the address in `HEALTH_URL`, with a status code below 400.
4. **When it does not answer, it goes back.** The version from before runs again, and you see the last lines of the log.

So you can always try. The worst result of an update that fails is a gap of some seconds or, at most, of the time in
`HEALTH_TIMEOUT`.

| At the end | Means | Exit code |
|---|---|---|
| `my-app is running` | Done | 0 |
| `Putting the previous version back` | The new version did not work. The old one runs | 1 |
| `The service was removed again` | The first installation did not work. There was no old version | 1 |
| `ERROR: ...`, and nothing else | A check failed. Nothing has changed | 2 |

What exactly happens inside, and which files are written, is in [Linux](linux.md#what-the-installer-sets-up) and [Windows](windows.md). What counts as a
version that works is in [Operations](operations.md#update).

## After the first day

| You want to | Linux | Windows |
|---|---|---|
| Run a new version, or go back to an old one | `sudo ./toolkit.sh update my-app 1.1.0` | `.\toolkit.ps1 update my-app 1.1.0` |
| Change a setting | Edit `service.conf`, then `install my-app` | The same |
| See whether it works | `sudo ./toolkit.sh status my-app` | `.\toolkit.ps1 status my-app` |
| Read its log | `sudo ./toolkit.sh logs my-app -f` | `.\toolkit.ps1 logs my-app -Follow` |
| See who installed what, and when | `sudo ./toolkit.sh history my-app` | `.\toolkit.ps1 history my-app` |
| Remove it and keep its data | `sudo ./toolkit.sh uninstall my-app` | `.\toolkit.ps1 uninstall my-app` |

## Then: production

A running application is not yet one that people can rely on. `audit` shows what is missing on this server, with the command that
repairs it. What it cannot see, such as HTTPS from outside, a backup that was restored once, and an alert that reaches a
person, is in the guides [Production in depth](production/README.md), step by step.
