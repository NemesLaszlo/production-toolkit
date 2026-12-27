# Changelog

What users notice, newest first. There are no releases: `main` is what counts, and a server takes a fixed commit.

## 2026-12-27

- New: [Plan the infrastructure](docs/infrastructure.md) shows in ten diagrams what stands around an application: at a client, at a client and open to the internet, hosted by your company, clients kept apart, sign-in for
  your own users and for users from outside, and the internal database from a file to a second copy.
- New: [Prepare your application](docs/prepare-app.md) explains what an application needs before it goes to a server: a health check, settings from outside, an address and a port,
  logs, one folder for data, and a clean stop. With complete examples for Node.js, Python, .NET and Java, and the technical details of each step.
- [Start a new project](docs/new-project.md) is written again, in seven steps. Each one says what you do, why, and what you have at the end.
- On the website, a name such as `service.conf` stays in one piece in tables, and wide tables fit. "What's new" is in the list of pages only.
- The Dockerfiles set `DATA_FOLDER=/data`, and for Node.js and Java `HOST=0.0.0.0`, for applications that read these variables. Copied ones stay as they are.
- Step by step on Linux, the service does not start a program again that ends with the exit code 78, which means that a setting is wrong. To get this in a service that runs already, add
  `RestartPreventExitStatus=78` to it.
- The guide for Linux shows where the database comes from, how to install the runtime for the whole system, and what Node.js needs on the server. [First app](docs/first-app.md)
  shows how to create your own account when a server only has `root`, and [Go live on Linux](docs/by-hand/go-live-linux.md) how to bring back the passwords and the database,
  without the copy working with real data.
- The guides for Windows have the lines that .NET needs before the build, say that the backup needs a share in the same domain, and let administrators own the folder for
  applications on a second disk.
- The guides for Linux, Docker, Kubernetes and HTTPS explain more: where a server and a name come from, how your files get onto the server, what each word means, and what happens inside. With new diagrams.
- **Only the application's own user can read its program now.** Until today, every user of the server could read the files of a program, although nobody could
  change them. The first installation with a `service.conf`, and the guides step by step, close the folder: `/opt/my-app` on Linux, and the folder of the application on
  Windows. **An installed service is not changed.** `audit` and `production-check` say when a folder is open, and print the command that closes it. Look first
  whether another program, such as a web server or a backup, reads files in there.
- Step by step on Windows, one [`update.ps1`](by-hand/windows/update.ps1) starts another version of a service, a scheduled task or a site in IIS. It finds out by itself what the name belongs to, and takes the
  same values as `update-service.ps1`, `update-task.ps1` and `update-site.ps1`, which it replaces. A script of your own that calls one of them needs the new name.
- The guides for [IIS](docs/by-hand/iis.md) and [Windows](docs/by-hand/windows-service.md) put the application on a second disk when there is one, in `D:\Apps`, and in IIS
  also the log of the site. A full disk then does not stop Windows. `C:\inetpub` stays where it is, because Microsoft does not support moving it.
- **On Windows, each program that runs as a scheduled task gets a local account of its own.** Until today it was `LOCAL SERVICE`, which all programs share, so each could read the
  files and passwords of the others. With a `service.conf`, the installer creates the account and `uninstall` removes it: [Accounts](docs/windows.md#accounts). Step by step, the new
  `new-account.ps1` does. **A service that is installed without `ACCOUNT` changes to its own account at the next `install` or `update`.** To keep the old one, write `ACCOUNT=LOCAL SERVICE`.
  When the installer then prints a `NOTE` about `ENV_FILE`, run its command: it takes the right to read the passwords away from the old account.
- Windows: an update that worked was taken back now and then with "it stopped right after the start", when the program wrote its state at the same moment at which the
  installer looked. That does not happen any more.
- **Do you back up a database with the line of the guide for Linux?** The dump is in `/var/lib/my-app-backup` now, which only root can open. In the data folder, an
  application that somebody has taken over could put a link in its place, and root would write to wherever it points. Copy `my-app-backup.service` again, add the new
  [line for the dump](docs/by-hand/linux.md#7-a-backup-every-night), and delete `/var/lib/my-app/database.dump`.
- Linux: `toolkit.sh status my-app` ends with the exit code 2 when only root can read the settings of the service, so that its health address was not asked. It ended with 0 before.
- `new` with a data folder also writes `ENV=DATA_FOLDER=...`, so the application knows where the folder is.
- Windows: a program that runs is not shown as stopped any more, when somebody looked at its state at the moment it started.
- [Deploy to IIS](docs/by-hand/iis.md) says what each feature of IIS is for, and has a section on [Windows Authentication](docs/by-hand/iis.md#windows-authentication), for users who sign in with their Windows account: the feature, the site, the code, the
  domain, the browsers, and what goes wrong.
- `audit` and `production-check` look at every disk that the application uses, and not only at the one of the system.
- The way step by step now ends in production, without `service.conf`: [Go live on Linux](docs/by-hand/go-live-linux.md), also for Docker,
  [Go live on Windows](docs/by-hand/go-live-windows.md), and new steps in [Deploy to Kubernetes](docs/by-hand/kubernetes.md). New are `production-check.sh` and
  `production-check.ps1`, which show what is still missing, a second backup job for Docker that takes the copies to another place, settings for a monitoring that
  sends a mail, and backups that call your monitoring after a success.
- The Gateway in `kubernetes/gateway` runs two proxies on different nodes. With one, no application could be reached while its node restarted. Apply the
  folder again to get the second one.
- Every guide for a deployment has a diagram now. New ones show what is on the server after the way step by step, the way to the first users, the alerts of a
  cluster, and how an image is built and published. Ten older ones are correct again: IIS, the way without `service.conf` and the second proxy were missing in them.
- The groups of the website have new names: "Deploy step by step", "Deploy with one command" and "Production in depth". All addresses are the same.
- The [license](LICENSE) is PolyForm Shield 1.0.0, and no longer "all rights reserved". Everybody may use, copy and change the toolkit for free, also at
  work, but not to make a product that competes with it.
- [Deploy to Kubernetes](docs/by-hand/kubernetes.md): the chart and the files for the cluster step by step, with a `values.yaml` for production in
  [`by-hand/kubernetes`](by-hand/kubernetes/values.yaml). A test follows the page in a cluster, up to a request over HTTPS.

## 2026-12-26

- [Deploy your first app](docs/first-app.md): one short page for each platform, from your files to a running application.
- Step by step, without `service.conf`: [Linux](docs/by-hand/linux.md), [Docker](docs/by-hand/docker.md), HTTPS with
  [nginx](docs/by-hand/https.md) or [Apache](docs/by-hand/https-apache.md),
  [IIS](docs/by-hand/iis.md) and [Windows services](docs/by-hand/windows-service.md), with ready files and one small
  script for each step in [`by-hand/`](by-hand). The tests run the commands of these pages.
- [Which script does what](docs/scripts.md): every file of the toolkit, when you need it, and what it changes.
- `toolkit.sh` and `toolkit.ps1`: one command for everything, with the name of the application and not the path of a file. New are `new`, which
  writes a `service.conf`, `update NAME VERSION`, `audit`, which shows what is missing for production, and `history`. The scripts in `linux/` and
  `windows/` work as before.
- Windows: `TYPE=iis` runs a web application in IIS itself, with the same checks and the same way back.
- `docker/`: Dockerfiles for .NET, Node.js, Python, Java and static sites, a script that builds, and one that checks any image.
- `kubernetes/deploy.sh`: checks, installs, updates and goes back with the chart.
- `update` and the scripts in `pipeline/` accept versions such as `1355`, `v1.4.0` and `1.0.0-rc.1`, and no longer only `1.4.0`. `latest` stays
  refused. `deploy.sh` and `deploy.ps1` find out by themselves what stands in front of the version. To get this, copy them to the server again. With an old copy still there, do
  not run `toolkit.sh update` at the same time.
- `service.conf`: the key `WORKING_FOLDER` says where a program starts. The files in this folder must not be writable for other users.
- Two installations of the same service at the same time are refused.
- Compose without `HEALTH_URL`: the installer waits until a container runs, and notices a failure that comes before that. A project that is still
  starting after `HEALTH_TIMEOUT` counts as started, as before, and the installer says so.
- Linux: an update of a Compose project that was still starting could be taken back, although the new version was fine.
- `examples/`: the nginx image without root has moved to `nginx/nginx-unprivileged`. The old name gets no updates any more: change it in your
  own files too.
- `linux/lib.sh` is now four files in `linux/lib/`, and `windows/lib.ps1` three. Copy the whole folder, not single files.
- nginx, Apache and IIS: other sites cannot show the application in a frame any more, unless its own `X-Frame-Options` or
  `frame-ancestors` in its content security policy allows it. A server gets this when you set up its proxy again, and with IIS and
  win-acme at the next renewal after an update of the toolkit. If other sites are meant to embed the application, read
  [Security headers](docs/reverse-proxy.md#security-headers) first.
- IIS: `setup.ps1` has the switches `-Hsts` and `-AllowFrames`. `Strict-Transport-Security` that was switched on by hand in `web.config` got
  lost at the next certificate renewal: use `-Hsts` instead.
- Windows: an update that fails goes back to the old version also when the service writes into its log at that moment. Showing the last log
  lines could end `install.ps1` before that.
- Kubernetes: the guides ask for 1.35 or later, because 1.34 gets no fixes any more. The chart still installs on 1.34.

## 2026-12-25

The first version.

- `service.conf`: one file that describes a program, a Docker container or a Compose project, for Linux and Windows.
- Production guides for Linux, Windows Server, Docker, Kubernetes, several servers and company networks, and a page that explains every security setting.
- Linux: `install.sh` and `uninstall.sh` for systemd services and timers.
- Windows: `install.ps1`, `uninstall.ps1` and `service.ps1` for scheduled tasks and native Windows services.
- Checks before the first change, a check of the new version after the start, and the way back to the old one.
- Few rights by default: an own account and a systemd sandbox on Linux, and services in the examples that run without root.
- Reverse proxy configurations for nginx, Apache and IIS, and HAProxy as a load balancer for several servers.
- Encrypted backups with restic for files and for PostgreSQL, with a tested restore.
- `pipeline/`: deploy scripts for Linux and Windows that accept nothing but a version, and one that updates several servers in turn.
- A Helm chart for Kubernetes, with Gateway API and Ingress, and the files that a cluster needs around it.
- AI features: guides for calls to a model, RAG with Azure AI Search, matching, document workflows, safety and quality, with tested parts to
  copy in `ai/`: services and models from the settings, one function for all calls, a job worker for PostgreSQL and SQL Server, a search that
  checks rights, vectors in groups, a check of uploaded files, and an example application.
- `agents/`: a skeleton for coding agents on GitHub, with gates that no model can change.
- [Start a new project](docs/new-project.md): the way from an idea to production, and what to copy in each step.
- Diagrams for every topic, examples and tests.
- The documentation as a [website](https://nemeslaszlo.github.io/production-toolkit/) with search.
