# Design

Why the toolkit is built the way it is, for everybody who wants to change it or build something similar.

![One server, or several behind a load balancer: step by step, or with service.conf and one command. systemd runs the application on Linux, and a scheduled task, a Windows service or IIS on Windows. A cluster: values.yaml and the Helm chart on Kubernetes. Users come in over HTTPS through nginx, Apache, IIS or a Gateway](diagrams/overview.png)

## Decisions

**Settings are data, the scripts are the same for everybody.** A script that each project copies and edits exists in as
many versions as there are projects, and a mistake in it is repaired in one of them. `service.conf` is never executed
either: a file with `NAME=$(...)` that is read by a shell runs commands as root.

**Small scripts in the language of the system.** Bash and PowerShell 5.1 are there, on every server, also without
internet access. Nothing has to be installed before something can be installed.

**One command with a name, and the scripts behind it.** `toolkit.sh` and `toolkit.ps1` only find the file that belongs to a name. The work is
done by scripts with one task each, which a pipeline or another tool can call without them.

**The system does the work.** systemd restarts, logs, limits rights and keeps time better than a script could. The Linux
installer only writes a unit, and nothing of the toolkit runs afterwards. Task Scheduler does much less, so Windows needs
a small runner.

**No half states.** Every check comes before the first change. After it, there are two results: the new version runs, or
the old one does. That also holds when somebody presses Ctrl+C, and on Linux when the connection is lost. Windows ends the
installer together with an SSH connection, without a chance to clean up, so `deploy.ps1` works outside of it. When a
computer loses power in the middle, run the installer again, after an update with the last version that worked.

**What was installed runs, and not what is being edited.** A service that reads `compose.yaml` from the folder of the
application starts with a half-finished edit after the next reboot, and cannot go back after a failed update. The installer
therefore copies it.

**The strict settings are the default, and each one can be loosened.** Nobody comes back later to make a service that works
more secure. [The list, with reasons](hardening.md).

**Refuse, and say why.** Unknown keys, a missing file for a volume, a folder that others can write to: all of them could
be a warning. Warnings are not read, least of all in a pipeline. Each error names the command that repairs it.

**Do not touch what belongs to others.** Units carry a marker line, containers a label. An installer that finds
something with the same name and without that sign stops.

**Never delete data.** The uninstaller prints the commands. The person who runs them knows what is in the volume.

## Lessons

These cost somebody an evening. Each one is a line of code or a test here.

### systemd

- After five quick failures, systemd gives up for good, `Restart=always` or not. `StartLimitIntervalSec=0` changes that.
- `TimeoutStopSec` must be longer than the time that `docker stop` gives the application. Otherwise systemd kills the
  docker command in the middle of the shutdown.
- `ExecStop` is skipped when a job runs into its time limit. The container then goes on without a parent. `ExecStopPost` always
  runs.
- Arguments go through two languages: quotes and `\` for the command line, `%` and `$` for systemd's own variables.
- `RestartPreventExitStatus` separates "try again" from "ask a person".
- A filter for system calls ends the program without a word, unless `SystemCallErrorNumber=EPERM` turns it into an error that
  the program can report.
- `MemoryDenyWriteExecute=yes` is in many lists of recommended settings, and stops .NET, Java and Node.js.

### Docker

- `docker run --rm` removes the container some time **after** its end. A quick restart finds the name still taken. An
  explicit `docker rm` waits.
- After a power failure the old container is still there, so it is removed before every start.
- The docker command is only a client. Killing it does not stop the container.
- Docker creates a missing file of a volume as a folder.
- A new volume gets the owner of the folder in the image. If the image does not have the folder, it belongs to root, and an
  application without root cannot write.
- PostgreSQL and Redis need root only to change the owner of their folder. With `user:` they do without it from the start.
- Inside the snap package, Docker has another service name and does not support `no-new-privileges`.

### Windows

- Ctrl+C is the only polite way to stop a console program. It reaches every program of the console, the sender included,
  which therefore has to ignore it for itself.
- Whether a program hears Ctrl+C is inherited from its parent. A runner that ignores it at the wrong moment starts
  programs that cannot be stopped.
- Ending a program does not end what it started. A job object with `KILL_ON_JOB_CLOSE` does, also when the runner is killed.
- A path with spaces and without quotes in a service (`C:\Program Files\...`) lets Windows try `C:\Program.exe` first, an
  old way to take over a computer.
- `sc.exe failure` alone only covers crashes. An ordinary end with an error needs `sc.exe failureflag` too.
- `-RandomDelay` of a trigger is no fixed delay, and tasks have a priority below normal and end after three days, unless
  told otherwise.
- "If the task fails, restart every ..." in Task Scheduler is about tasks that could not be started. When the program
  crashes, nothing happens. A second trigger every minute does the work, and is ignored while the task runs.
- A task for a user without the right "Log on as a batch job" is registered without a complaint and never starts. `LogonUser`
  with the logon type "batch" finds out before the old version is stopped.
- `Win32_Service.Change` with an empty password fails with 22. For accounts without a password, leave the value out.
- IIS reads the messages of a WebSocket that it passes on, while nginx and Apache pass on bytes.
- PowerShell 5.1 loses quotes inside arguments of programs, reads files without a byte order mark as ANSI, and turns every
  line that a program writes to stderr into an error.
- Account names are translated ("NT-AUTORITÄT" in German). SIDs are not.

### Everywhere

- Something that checks its own update must find out whether the program **stays** up. Starting is not enough.
- A test that installs and uninstalls real services finds more than any mock. The tests here run on real systemd, a real Task
  Scheduler and a real Docker engine.

## What it does not do

No updates without an interruption (that takes two copies and a load balancer, or Kubernetes), no management of many
servers, no certificates, no monitoring. For each there are good tools, and they work together with a plain service.

## Tests

![Every pull request runs the code checks, five Linux distributions, Windows with both PowerShell editions, Kubernetes, the images and proxies, the AI parts with real databases, and the commands of the pages step by step](diagrams/pipeline.png)

| | Runs on | Covers |
|---|---|---|
| `tests/linux/config.sh` | Any Linux | `service.conf` and the units made from it |
| `tests/linux/services.sh` | systemd, root | Install, update, rollback, uninstall, jobs, Docker, Compose, a restart of the Docker engine. Also the commands of the guides step by step for [Linux](by-hand/linux.md), [Docker](by-hand/docker.md), [HTTPS](by-hand/https.md) and [going live](by-hand/go-live-linux.md), taken from the page |
| `tests/linux/run-in-docker.sh` | Docker | Both of the above in throwaway machines with Ubuntu, Debian and Rocky Linux. Also `examples/production`: install, back up, lose the data, restore |
| `tests/windows/Config.Tests.ps1`, `Run.Tests.ps1` | Windows | `service.conf`, the runner |
| `tests/windows/Scripts.Tests.ps1` | Windows | The real scripts from `new` to `uninstall`, with stand-ins for Task Scheduler, IIS and Docker. Installs nothing |
| `tests/windows/helpers.ps1`, `guide.ps1`, `stubs.ps1` | Windows | No tests: what several of these files share, the commands out of a guide, and the stand-ins |
| `tests/windows/Services.Tests.ps1` | Windows, administrator | The same as for Linux, plus native services, accounts with a password, and an update over SSH |
| `tests/windows/Iis.Tests.ps1` | Windows Server, administrator | [IIS](reverse-proxy.md#tests) as a reverse proxy |
| `tests/windows/IisApp.Tests.ps1` | Windows Server, administrator | [Applications in IIS](deploy/iis.md): install, update, rollback, certificate, uninstall |
| `tests/windows/ByHand.Tests.ps1` | Windows Server, administrator | The commands of the guides step by step for [IIS](by-hand/iis.md), [Windows](by-hand/windows-service.md) and [going live](by-hand/go-live-windows.md), taken from the page |
| `tests/docker-images.sh` | Docker | [`docker/`](../docker/README.md): builds every Dockerfile with a small application, checks it, and publishes to a registry of its own |
| `tests/prepare-app.sh` | Docker | The complete examples of [Prepare your application](prepare-app.md) for Node.js, Python and .NET, taken from the page: health check, settings, data folder, stop. The one for Java is not tested |
| `tests/kubernetes-deploy.sh` | Bash | What `kubernetes/deploy.sh` refuses, asks and prints, without a cluster |
| `tests/helm.sh`, `tests/helm-install.sh` | Helm, a kind cluster | [The chart](kubernetes.md#tests) |
| `tests/by-hand-kubernetes.sh` | A kind cluster | The commands of [Deploy to Kubernetes](by-hand/kubernetes.md), taken from the page: Gateway, installation, an update without a gap, a version that does not start, alerts, the closed network |
| `tests/reverse-proxy.sh` | Docker and openssl | [nginx and Apache](reverse-proxy.md#tests), and HAProxy in front of two servers that stop one after the other |
| `ai/dotnet/AiParts.Tests` | .NET 10 | [The parts for AI features](ai/README.md), with a small server that answers like the model |
| `tests/ai/search_test.py` | Python, and Microsoft's description of the API | [The search templates](ai/rag.md) and `search.py`, with a small server that answers like the service |
| `tests/ai/jobs.sh` | Docker and .NET 10 | [The job queue](ai/model-calls.md#longer-than-a-few-seconds-a-job) in both databases: eight workers at once, a dead one, a cancelled job, and the C# worker |
| `tests/ai/factory.sh` | Bash and Git | [The gates for coding agents](ai/coding-agents.md) against changes that must not pass |
| `tests/rollout.sh` | Bash | The order of `pipeline/rollout.sh`, and what it does after a failure |
