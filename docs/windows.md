# Windows

Works in Windows PowerShell 5.1, which every Windows has, and in PowerShell 7. Every part is tested in both, on Windows Server
2025. For a whole server, from the firewall to the backup, follow [Production on Windows Server](production/windows.md).

![An ordinary program becomes a scheduled task, a program written as a Windows service becomes a service, a container becomes a task](diagrams/windows-types.png)

## Install a service

Open PowerShell with "Run as administrator".

```powershell
.\windows\install.ps1 -Config 'C:\Program Files\MyApp\service.conf'
```

| Command | |
|---|---|
| `.\windows\install.ps1 -Config FILE` | Installs. Run it again after every change, also to update |
| `.\windows\install.ps1 -Config FILE -Check` | Only checks |
| `.\windows\install.ps1 -Config FILE -Print` | Shows the resolved settings |
| `.\windows\service.ps1 list` | All services of the toolkit |
| `.\windows\service.ps1 status my-app` | State, restarts, last exit code, next run |
| `.\windows\service.ps1 start my-app` | Also `stop` and `restart` |
| `.\windows\service.ps1 log my-app -Follow` | The log |
| `.\windows\uninstall.ps1 -Name my-app` | Removes the service and keeps its data |

The exit code of `install.ps1` is 0 when the service runs, 1 when the new version did not come up and the old one was put
back, and 2 when a check failed and nothing was changed.

When Windows refuses to run the scripts, they carry the mark of a download, or the execution policy is strict:

```powershell
Get-ChildItem .\windows\*.ps1 | Unblock-File
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Config service.conf
```

## How it works

Windows only accepts a program as a service when it answers to the service manager. Most programs do not, and
`sc.exe create` with such a program ends in error 1053. The toolkit therefore creates a **scheduled task** that starts with the
computer, before anybody signs in. Task Scheduler starts programs but does not look after them, so the task runs a small
script, `run.ps1`, that does what systemd does on Linux:

![A service on Windows](diagrams/windows.png)

- It starts the program again when it ends.
- It writes the output to `C:\Program Files\service-deployment-toolkit\<name>\logs\service.log`, and starts a new file
  every 10 MB. Five old files are kept.
- It stops the program with Ctrl+C, so that it can finish its work, and ends it after `STOP_TIMEOUT` with everything that
  it started.
- When `run.ps1` itself is killed, Windows ends the program with it. The task has a second trigger, every minute, which
  starts both again. While they run, it does nothing.

The runner always uses Windows PowerShell 5.1, whichever edition you install with. PowerShell 7 is a program that gets
updates, and an update ends everything that runs with it.

Some companies forbid compiled code in PowerShell (WDAC, AppLocker). Then the runner can neither send Ctrl+C nor tie the program
to itself: a stop cuts the program off, and it can go on alone when `run.ps1` is killed. The check of a password before an
update is not possible either.

The defaults of a task do not suit a service. The installer changes them: no end after three days, no stop on battery
power, a normal instead of a low priority.

**Use `service.ps1 stop`, not "End" in Task Scheduler.** "End" cuts the program off in the middle of its work, and leaves a
container running, and the next trigger starts it again. "Run" does not start a service that you have stopped with
`service.ps1`: the last request, in `request.txt`, counts. Use `service.ps1 start`.

## Accounts

A program runs as `LOCAL SERVICE`, which may do little on this computer and is nobody on the network. The installer gives
it read access to the folder of the application and write access to each `WRITABLE_PATH`.

For access to file shares or to SQL Server with Windows authentication, take another account:

| `ACCOUNT=` | On the network | Password |
|---|---|---|
| `NETWORK SERVICE` | The account of the computer | None |
| `DOMAIN\my-app$` | A [group managed service account](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview), the best choice in a domain | Windows takes care of it |
| `DOMAIN\user` | That user | `install.ps1 -Credential (Get-Credential 'DOMAIN\user')`. The service stops working when the password changes |

A managed account or an ordinary user needs the right "Log on as a batch job", or "Log on as a service" for a native
service. The toolkit does not grant it, because in a domain it comes from a group policy. For an ordinary user, the
installer checks the password and this right before it stops the old version.

To change from an ordinary user to another account, run `uninstall.ps1` first: going back would need the old password.

`LOCAL SERVICE` is shared: two services that run as it can read each other's files. Where that matters, give each its own
account.

## Native services

`NATIVE_SERVICE=yes` is for a program that was written as a Windows service, for example with
`AddWindowsService()` in .NET. It appears in the Services console, and `Start-Service`, `Stop-Service` and
`Get-Service` work as usual. It gets an account of its own, `NT SERVICE\<name>`, without a password, and Windows
starts it again when it fails.

- Its working folder is `C:\Windows\System32`. Let the program find its files relative to itself, with
  `AppContext.BaseDirectory` in .NET.
- Its variables (`ENV`) are in the registry, where every user can read them. `ENV_FILE` is therefore refused.
- It writes its own log. .NET uses the event log.
- `STOP_TIMEOUT` and `NO_RESTART_EXIT_CODE` have no effect. Windows decides how long it waits, and starts the service again
  after every error.

## Where to put the application

`C:\Program Files\MyApp` is a good place. A new folder directly below `C:\` lets **every user** create and change files in
it. The installer refuses that, because they could change what the service runs, and prints the command that repairs the
rights.

Do not put anything into `C:\Program Files\service-deployment-toolkit`. The installed services are there, one folder for each.
The toolkit itself can be in any other folder that only administrators can change, such as `C:\Program Files\ServiceToolkit`.

## Docker

| | |
|---|---|
| Windows 10 and 11 | Docker Desktop with Linux containers. It **only runs after a user has signed in**. The service waits for it, so after a reboot nothing runs until then |
| Windows Server | Docker Desktop is not supported. The Docker engine runs Windows containers, starts with the computer and needs no user. For Linux containers, take a Linux server |

A service that has to be up after a reboot without anybody signing in does not belong on Docker Desktop.

The task runs as `SYSTEM`, which does not know the Docker settings of your user. The installer notes the address of the
engine that `docker` uses at that moment. After switching between Linux and Windows containers, install again. A login
to a private registry is not copied: the installer downloads the image as you, and the service then finds it on the
computer.
