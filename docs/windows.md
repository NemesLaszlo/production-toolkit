# Windows

**New here?** Follow [Windows with IIS](deploy/iis.md) for a web application, or [Windows service](deploy/windows-service.md) for any other
program. This page is for looking things up. For a whole server, from the firewall to the backup:
[Production on Windows Server](production/windows.md).

Works in Windows PowerShell 5.1, which every Windows has, and in PowerShell 7. Every part is tested in both, on Windows Server
2025.

![A web application becomes a site in IIS, an ordinary program a scheduled task, a program written as a Windows service a service, and a container a task](diagrams/windows-types.png)

## Commands

Open PowerShell with "Run as administrator", and go to the folder of the toolkit. `my-app` is the name of your application.

| Command | What happens |
|---|---|
| `.\toolkit.ps1 new my-app` | Creates `C:\Program Files\my-app\service.conf` and a file for passwords. Asks what it needs to know, or takes it from [options](#create-the-settings-without-questions) |
| `.\toolkit.ps1 check my-app` | Runs every check of the installation and changes no service. An image that is missing is downloaded, and stays |
| `.\toolkit.ps1 install my-app` | Installs it, or applies a change of `service.conf` |
| `.\toolkit.ps1 update my-app 1.1.0` | Writes the version into `service.conf`, or into the Compose file, and installs. When that fails, the file names the old version again |
| `.\toolkit.ps1 audit my-app` | Shows what the service and the server still need for production, and changes nothing |
| `.\toolkit.ps1 status` | All services. With a name, one of them; the exit code is 1 when it does not work |
| `.\toolkit.ps1 logs my-app -Follow` | Follows the log. Without `-Follow`, its last lines |
| `.\toolkit.ps1 history my-app` | When which version was installed, by whom, and how it ended |
| `.\toolkit.ps1 restart my-app` | Also `stop` and `start`. For a job, `start` runs it now |
| `.\toolkit.ps1 show my-app` | Prints the settings that `install` would use |
| `.\toolkit.ps1 uninstall my-app` | Removes the service and keeps its data |

The name leads to `C:\Program Files\my-app\service.conf`, or to the file from which the service was installed. When yours is in another place,
give the path in the place of the name: `.\toolkit.ps1 install D:\Apps\shop`.

The exit code is 0 when the service runs, 1 when the new version did not come up and the old one was put
back, and 2 when a check failed and nothing was changed.

### Create the settings without questions

```powershell
.\toolkit.ps1 new my-app -Site releases\1.0.0 -HostName app.example.com -Certificate THUMBPRINT
.\toolkit.ps1 new my-app -Program releases\1.0.0\my-app.exe -Port 8080 -Health /health -Data data
.\toolkit.ps1 new my-app -Image ghcr.io/me/my-app:1.2.3 -Port 8080:80 -Health /health -Data /data
.\toolkit.ps1 new my-app -Compose
```

`Get-Help .\windows\new.ps1 -Detailed` explains every option.

### The scripts behind it

`toolkit.ps1` finds the file for a name, and calls a script in [`windows/`](../windows): `new.ps1`, `install.ps1`, `update.ps1`, `audit.ps1`,
`service.ps1` or `uninstall.ps1`. Each works on its own too, with the path of the file:

```powershell
.\windows\install.ps1 -Config 'C:\Program Files\my-app\service.conf' -Check
```

When Windows refuses to run the scripts, they carry the mark of a download, or the execution policy is strict:

```powershell
Get-ChildItem -Recurse -Include *.ps1 | Unblock-File
powershell -ExecutionPolicy Bypass -File .\toolkit.ps1 install my-app
```

## How it works

Windows only accepts a program as a service when it answers to the service manager. Most programs do not, and
`sc.exe create` with such a program ends in error 1053. The toolkit therefore creates a **scheduled task** that starts with the
computer, before anybody signs in. Task Scheduler starts programs but does not look after them, so the task runs a small
script, `run.ps1`, that does what systemd does on Linux:

![A service on Windows](diagrams/windows.png)

- It starts the program again when it ends.
- It writes the output to `C:\Program Files\production-toolkit\<name>\logs\service.log`, and starts a new file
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

**Each program gets a local account of its own**, with the name of the service. No application can then read the files and passwords of another one. The
first installation creates the account, and gives it read access to the folder of the application and to `ENV_FILE`, and write access to each
`WRITABLE_PATH`. `uninstall` removes the account and its rights again. The data stays.

You have nothing to do for it, and there is no password to keep. For files and shares on **other** computers, and for SQL Server with Windows Authentication,
this account is a stranger. Then name another one:

| `ACCOUNT=` | On the network | Password |
|---|---|---|
| `NETWORK SERVICE` | The account of the computer | None |
| `DOMAIN\my-app$` | A [group managed service account](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview), the best choice in a domain | Windows takes care of it |
| `DOMAIN\user` | That user | `install.ps1 -Credential (Get-Credential 'DOMAIN\user')`. The service stops working when the password changes |

A managed account or an ordinary user needs the right "Log on as a batch job", or "Log on as a service" for a native
service. The toolkit does not grant it, because in a domain it comes from a group policy. For an ordinary user, the
installer checks the password and this right before it stops the old version.

An account that you name in `ACCOUNT` also has to read `ENV_FILE`. `check` says so, with the command.

To change from an ordinary user to another account, run `uninstall.ps1` first: going back would need the old password.

**Why not `LOCAL SERVICE`?** Windows has this account for services with few rights, and `ACCOUNT=LOCAL SERVICE` works. But all programs with it are one and the
same account: each of them can read the files and passwords of all others. `audit` names the services that share an account.

### In detail: the account of a service

- **The password** has 48 characters and comes from the random numbers of Windows. The installer hands it to Task Scheduler, which keeps it, and shows it to nobody. It does not
  end, and an update keeps it.
- **When you change `SCHEDULE`, `DESCRIPTION` or `ACCOUNT`, there is a new password,** also when that installation fails and the old version comes back. Windows wants it for a
  change of the task, and nobody knows the old one. The program then
  cannot read any more what it has encrypted with Windows (DPAPI). By default, ASP.NET Core does that with the keys of its cookies: users sign in again. For anything that must not get lost,
  [name a folder for the keys](https://learn.microsoft.com/aspnet/core/security/data-protection/configuration/overview) below your data folder.
- **Its rights:** it is in no group, and has one right more than any ordinary user, "Log on as a batch job", without which no task starts. A group policy of your company can set
  this right, and replaces what the installer has added when Windows reads it the next time. The task then does not start any more, perhaps only after the next restart. Ask whoever looks
  after the policy to add the account.
- **How the installer finds it again:** by its description, `toolkit service: <name>`. It never touches an account without this description. When there is another account
  or group with the name, `check` says so, and nothing is changed. That is also the case when you came from the way
  [step by step](by-hand/windows-service.md#remove-the-task): remove the task and its account there first. The data stays.
- **A name with more than 20 characters** is too long for a Windows account. The account then has the first 11, a hyphen, and 8 characters that are computed from the whole name.
- **A domain controller has no local accounts.** The installer stops there before it changes anything. Name a managed account.
- **Windows creates a profile** for the account at the first start, such as `C:\Users\my-app`. This one start can take half a minute. `HEALTH_TIMEOUT` counts from the moment at
  which the program runs.
- **The profile stays after `uninstall`,** because a program can keep something there, for example the keys with which ASP.NET Core encrypts its cookies. The command that deletes it
  is printed. Run it after the next restart of the server: Windows can keep the profile open until then. A new installation gets a new account with a new profile, so let the
  program write what it needs into its data folder.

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

Best on a second disk, in `D:\Apps\my-app`: data grows, and a full disk of Windows stops the whole server.
[How to create this folder](deploy/windows-service.md#on-a-second-disk). Without a second disk, `C:\Program Files\my-app` is a good place.

A new folder directly below `C:\` or on a new disk lets **every user** create and change files in it. The installer refuses that, because they
could change what the service runs, and prints the command that repairs the rights.

**Who can read it.** Below `C:\Program Files`, every user can read everything. So the first installation closes the folder of `service.conf`:
only administrators, the system and the account of the service can open it from then on. It says so in one line. It does this for a program and
for an ASP.NET Core application in IIS, and only when the folder has the name of the service. The installer never closes the folder of a service that is
installed already, because another program can count on it. `audit` tells you when every user can read it, and prints the commands.

**Who owns it.** Administrators, and not the account of the service. The owner of a file can always change it, so somebody who breaks into the
application could put another program in its place.

Do not put anything into `C:\Program Files\production-toolkit`. The installed services are there, one folder for each.
The toolkit itself can be in any other folder that only administrators can change, such as `C:\Program Files\ToolkitScripts`.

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
