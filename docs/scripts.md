# Which script does what

The toolkit is a folder with files and scripts. Nothing in it runs by itself, and you need only a few of them. This page names each one:
what it does, when you use it, and what it changes.

![The folders in the order in which you use them. On your computer, docker/ makes an image out of your code, and a registry stores it. On the server you choose one of two ways: by-hand/ with one file or script for each step, or toolkit.sh and toolkit.ps1 with service.conf, which call the scripts in linux/ and windows/. Both end with your service, which runs without the toolkit. In a cluster, kubernetes/ installs the chart in helm/. Then come reverse-proxy/ for HTTPS, production-check and audit, and pipeline/. ai/ and agents/ are parts for your code](diagrams/toolkit-map.png)

There are two ways to work with it. Both end with the same kind of service:

| | Step by step | With one command |
|---|---|---|
| **What you do** | You take one file or script for each step, and see what it does | You describe the application in `service.conf`, and one command does all steps |
| **Good when** | It is your first service, or you want to decide about every line | You have several applications or servers, or a pipeline does the updates |
| **You use** | [`by-hand/`](../by-hand), [`docker/`](../docker), [`reverse-proxy/`](../reverse-proxy) | `toolkit.sh` on Linux, `toolkit.ps1` on Windows |
| **Guides** | [Linux](by-hand/linux.md), [Docker](by-hand/docker.md), [Kubernetes](by-hand/kubernetes.md), HTTPS with [nginx](by-hand/https.md) or [Apache](by-hand/https-apache.md), [IIS](by-hand/iis.md), [Windows](by-hand/windows-service.md). Then go live on [Linux](by-hand/go-live-linux.md) or [Windows](by-hand/go-live-windows.md) | [Linux](deploy/linux-service.md), [Docker](deploy/docker-image.md), [Kubernetes](deploy/kubernetes.md), [IIS](deploy/iis.md), [Windows service](deploy/windows-service.md) |

Choose one way for each application. The commands of the second way do not know a service that you have set up by hand, and leave it alone.

## Step by step: the single parts

None of these needs a `service.conf`. Each script explains itself in its first lines.

| You want to | Take | It changes |
|---|---|---|
| Run a program on Linux | [`by-hand/linux/my-app.service`](../by-hand/linux/my-app.service), a file to copy | Nothing by itself |
| Run a container | [`by-hand/docker/compose.yaml`](../by-hand/docker/compose.yaml), a file to copy | Nothing by itself |
| Run a program on Windows | The files in [`by-hand/windows`](../by-hand/windows) | One task, service or site for each script |
| Give a program on Windows an account of its own | [`new-account.ps1`](../by-hand/windows/new-account.ps1) | One local account, and its right to run a task |
| Start a new version, and go back when it fails | `update.sh` in [`linux`](../by-hand/linux/update.sh) or [`docker`](../by-hand/docker/update.sh), and the scripts `update-...` in [`windows`](../by-hand/windows) | The version that runs |
| Back up, and restore | The backup files in the same folders | They write copies, and delete their own after some time. Only `restore.sh` replaces data, and it keeps the old data in an archive |
| Find out what is missing for production | [`production-check.sh`](../by-hand/linux/production-check.sh) on Linux, also for Docker, and [`production-check.ps1`](../by-hand/windows/production-check.ps1) on Windows | Nothing |
| Build an image | [`docker/build.sh`](../docker/build.sh), with a Dockerfile from [`docker/`](../docker/README.md) | An image on your computer. With `--push`, the registry too |
| Find out whether an image fits | [`docker/check.sh`](../docker/check.sh) | Nothing. It starts the image in containers of its own, and removes them |
| Put HTTPS in front, on Linux | [`nginx/app.conf`](../reverse-proxy/nginx/app.conf) or [`apache/app.conf`](../reverse-proxy/apache/app.conf), files to copy | Nothing by themselves |
| Put HTTPS in front, on Windows | [`reverse-proxy/iis/setup.ps1`](../reverse-proxy/iis/setup.ps1) | One site in IIS |
| Run it on Kubernetes | [`by-hand/kubernetes/values.yaml`](../by-hand/kubernetes/values.yaml), a file to copy, with [`helm`](../helm) itself or with [`kubernetes/deploy.sh`](../kubernetes/deploy.sh) | One application in the cluster |

## With one command

`toolkit.sh` does no work itself. It finds the `service.conf` of a name, and calls one script. On Windows, `toolkit.ps1` and the folder
`windows/` do the same.

| Command | Calls | What happens | It changes |
|---|---|---|---|
| `new my-app` | `linux/new.sh` | Asks what runs, and writes `/opt/my-app/service.conf` with an explanation of each line | Two new files. Never one that is there |
| `check my-app` | `linux/install.sh --check` | Looks for everything that could go wrong | Nothing. Images that are missing are downloaded |
| `show my-app` | `linux/install.sh --print` | Prints the systemd file that `install` would write | Nothing |
| `install my-app` | `linux/install.sh` | Checks, writes the systemd file, starts it, waits for an answer. Without one, it puts the old version back | The service. The first time also a user for the program, and the folder of the application, which it closes for other users |
| `update my-app 1.1.0` | `linux/update.sh` | Writes the version into `service.conf`, then the same as `install` | One line, and the service |
| `audit my-app` | `linux/audit.sh` | Shows what is missing for production | Nothing |
| `status`, `logs`, `start`, `stop`, `restart` | `systemctl`, `journalctl` | What the names say | What the names say |
| `history` | The journal | Shows who installed what, and when | Nothing |
| `uninstall my-app` | `linux/uninstall.sh` | Removes the service. Your data and files stay | The service |

**On servers that a pipeline updates**, two more scripts help: [`pipeline/deploy.sh`](../pipeline/deploy.sh) lets it choose a version and nothing
else, and [`pipeline/rollout.sh`](../pipeline/rollout.sh) updates several servers one after the other.

**These you never start yourself:** `linux/lib/*.sh`, and in `windows/` the files `lib.ps1`, `config.ps1`, `checks.ps1`, `iis.ps1` and `run.ps1`.
The others use them.

## What one line in service.conf becomes

This is a complete `service.conf`, and what `install` makes of each line on Linux:

| You write | On the server |
|---|---|
| `NAME=my-app` | The service `my-app`, in `/etc/systemd/system/my-app.service`, and an account of the same name |
| `TYPE=program` | The program runs directly. `docker` starts a container, `compose` several |
| `WORKING_FOLDER=./releases/1.0.0` | It starts in this folder. `update` changes the number |
| `COMMAND=/usr/bin/dotnet` | What is started |
| `ARGUMENT=MyApp.dll` | What it gets. One line for each argument |
| `ENV=ASPNETCORE_URLS=http://127.0.0.1:8080` | A variable that the program can read |
| `ENV_FILE=./my-app.env` | More variables, from a file that only root can read: the place for passwords |
| `WRITABLE_PATH=./data` | The only folder of yours that it can write to. It is created when it is missing. [Why your data belongs there](prepare-app.md#5-data-goes-into-one-folder) |
| `HEALTH_URL=http://127.0.0.1:8080/health` | `install` waits until this address answers, otherwise the old version comes back. [How to make such an address](prepare-app.md#1-an-address-that-says-whether-it-works) |

For a container, three lines are different:

| You write | On the server |
|---|---|
| `IMAGE=ghcr.io/me/my-app:1.0.0` | The image that runs, with its version. `update` changes the number |
| `PORT=127.0.0.1:8080:80` | Port 8080 of the server leads to port 80 in the container. `127.0.0.1`: only the server itself can reach it |
| `VOLUME=my-app-data:/data` | The folder `/data` of the container is a Docker volume, and stays when the container is replaced |

`ENV`, `ARGUMENT` and `COMMAND` end up in the systemd unit, the file in `/etc/systemd/system`, which every user of the server can read. That is why
passwords have a file of their own.

`sudo ./toolkit.sh show my-app` prints the result for your own file, and changes nothing. All keys: [service.conf](configuration.md).

## What is on the server afterwards

| | Linux | Windows |
|---|---|---|
| Your files, `service.conf`, passwords | `/opt/my-app` | `C:\Program Files\my-app` |
| What starts it | `/etc/systemd/system/my-app.service` | A task in Task Scheduler, below `production-toolkit`, a Windows service, or a site in IIS |
| Its log | `sudo journalctl -u my-app` | `C:\Program Files\production-toolkit\my-app\logs`. IIS and Windows services: the event log |
| Data | The folders in `WRITABLE_PATH`, and `/var/lib/my-app`. For containers, the volumes: `docker volume ls` | The folders in `WRITABLE_PATH`, or the volumes |
| Is the toolkit needed any more? | No, only for the next change | No. The small script that looks after the program was copied |

## The other folders

| Folder | What is in it |
|---|---|
| [`examples/`](../examples) | Complete applications to try, one for each type |
| [`ai/`](../ai) | Parts for AI features to copy into your code |
| [`agents/`](../agents) | A skeleton for repositories in which coding agents work |
| [`docs/`](.), [`site/`](../site) | These pages, and what makes a website of them |
| [`tests/`](../tests) | What checks all of it at every change |
