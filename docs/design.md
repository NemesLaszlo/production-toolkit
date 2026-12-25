# Design

Why the toolkit is built the way it is, for everybody who wants to change it or build something similar.

![Overview](diagrams/overview.png)

## Decisions

**Settings are data, the scripts are the same for everybody.** A script that each project copies and edits exists in as
many versions as there are projects, and a mistake in it is repaired in one of them. `service.conf` is never executed
either: a file with `NAME=$(...)` that is read by a shell runs commands as root.

**Small scripts in the language of the system.** Bash and PowerShell 5.1 are there, on every server, also without
internet access. Nothing has to be installed before something can be installed.

**The system does the work.** systemd restarts, logs, limits rights and keeps time better than a script could. The Linux
installer only writes a unit, and nothing of the toolkit runs afterwards. Task Scheduler does much less, so Windows needs
a small runner.

**No half states.** Every check comes before the first change. After it, there are two results: the new version runs, or
the old one does.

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

### Docker

- `docker run --rm` removes the container some time **after** its end. A quick restart finds the name still taken. An
  explicit `docker rm` waits.
- After a power failure the old container is still there, so it is removed before every start.
- The docker command is only a client. Killing it does not stop the container.
- Docker creates a missing file of a volume as a folder.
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

| | Runs on | Covers |
|---|---|---|
| `tests/linux/config.sh` | Any Linux | `service.conf` and the units made from it |
| `tests/linux/services.sh` | systemd, root | Install, update, rollback, uninstall, jobs, Docker, Compose, a restart of the Docker engine |
| `tests/linux/run-in-docker.sh` | Docker | Both of the above in throwaway machines with Ubuntu, Debian and Rocky Linux |
| `tests/windows/Config.Tests.ps1`, `Run.Tests.ps1` | Windows | `service.conf`, the runner |
| `tests/windows/Services.Tests.ps1` | Windows, administrator | The same as for Linux, plus native services |
| `tests/helm.sh`, `tests/helm-install.sh` | Helm, a kind cluster | [The chart](kubernetes.md#tests) |
| `tests/reverse-proxy.sh` | Docker | [nginx and Apache](reverse-proxy.md#tests) |
