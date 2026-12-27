# Deploy on Windows

A program that starts with the server, before anybody signs in, runs with few rights and comes back after a crash. You do every step
yourself and see what it does. Short steps are commands. For the longer ones, there are ready files and small scripts in the folder
[`by-hand/windows`](../../by-hand/windows). About 30 minutes, and 20 more for HTTPS.

This page and the next one, [Go live on Windows](go-live-windows.md), together lead to production: here the program gets its account, HTTPS and a
backup, and there the server becomes safe, somebody gets a message when something is down, and a check shows what is missing.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Windows service](../deploy/windows-service.md).

The example is called `my-app` and listens on port 8080 of this server. Use your own names.

**You need**

| | What it is, and where you get it |
|---|---|
| An application that is ready for a server | It says at an address such as `/health` whether it works, and reads its settings from outside. [Prepare your application](../prepare-app.md) shows both, with code |
| A server | Windows Server, or Windows 10 or 11, from your company or as a virtual machine in a cloud. You work on it with **Remote Desktop**, a program of Windows that shows the screen of the server on your own, with an account that is an administrator there |
| The runtime of your language | The program that runs yours, such as Node.js, Java or Python. Install it on the server, **for all users**. A .NET program that was published with everything included needs none, and Go and Rust need none either |
| For HTTPS: a name and a certificate | [The part about HTTPS](#https) says what they are and where you get them |
| A database, when your application uses one | One that this server can reach, such as SQL Server in your company or a managed database of a cloud, with its address, a user and a password. This page installs none |

Windows starts a program without anybody signed in, in one of two ways. Your program decides which one:

| Your program | Way |
|---|---|
| Was written as a Windows service. In .NET, that takes [a few lines](#build-it-and-bring-it-to-the-server) | [A Windows service](#a-program-that-was-written-as-a-windows-service) |
| Anything else: Node.js, Java, Python, an ordinary `.exe` | [A scheduled task](#any-other-program) |

The service manager is the part of Windows that starts and stops services. It sends them messages such as "stop", and a program has to be written for
that. Any other program ends in error 1053. So Task Scheduler runs it, which can start every program, and does it together with the server.

![IIS takes the requests over HTTPS and passes them to your program on port 8080. A program written as a Windows service is started by Windows, and any other program by a scheduled task. Both run it with an account for it alone, which can read the program and writes only to the folder data and its log. All of it is in one folder on a second disk, which other users cannot open](../diagrams/by-hand-windows.png)

## Build it, and bring it to the server

**Is your program in .NET? Then add these lines first.** They turn it into a Windows service, and let it read the file with its passwords. On your own
computer, nothing changes. In the folder of your project:

```text
dotnet add package Microsoft.Extensions.Hosting.WindowsServices --version "10.0.*"
```

`10.0` is the version of .NET that your application uses. Without `--version`, you get the package of the newest .NET. In `Program.cs`, the first line
is there already:

```csharp
var builder = WebApplication.CreateBuilder(args);
builder.Services.AddWindowsService();                                   // Windows can start and stop it
var secrets = Environment.GetEnvironmentVariable("SECRETS_FILE");       // the passwords. Step 3 of the service creates this file
if (secrets is not null) builder.Configuration.AddJsonFile(secrets);
```

**Build the program on your computer.** For .NET, this is one command.
[What to build for other languages](../deploy/windows-service.md#2-copy-your-program-to-the-server):

```text
dotnet publish -c Release -r win-x64 --self-contained -o publish
```

In Remote Desktop, create the folder `C:\Temp` on the server. Copy the folder `publish` on your computer with Ctrl+C, and paste it there with Ctrl+V.
When your company does not allow copying like this, use a network share or your pipeline. `C:\Temp` is only for the way: every user of the server can
read it, so delete `C:\Temp\publish` when you are done.

## Get the toolkit

Run everything in **Windows PowerShell**, opened with "Run as administrator":

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub, unpack it, and move the folder `production-toolkit-main` in it to this path. When Windows refuses to run the scripts, run these two in this folder:
`Get-ChildItem -Recurse -Include *.ps1 | Unblock-File` and `Set-ExecutionPolicy RemoteSigned -Scope LocalMachine`.

All commands below are run from this folder. These two lines come first, also in every new window. `$app` is the folder of your application, and
all commands below use it:

```powershell
cd 'C:\Program Files\ToolkitScripts'
$app = 'D:\Apps\my-app'      # without a second disk: 'C:\Program Files\my-app'
```

**Which disk?** Best a second one, such as `D:`. Data and logs grow. When they fill the disk of Windows, the whole server stops: no sign-in, no
updates, no other application. On a disk of their own, they only stop this one. Without a second disk, take `C:\Program Files\my-app`. Do not take
a new folder directly below `C:\` as it is: every user of the server can create files in it.

| File | What it does | For |
|---|---|---|
| [`update-service.ps1`](../../by-hand/windows/update-service.ps1) | Starts another version of a service, and goes back when it does not answer | A Windows service |
| [`start.cmd`](../../by-hand/windows/start.cmd) | Starts your program with its settings, and writes its log. **The only file that you change** | A scheduled task |
| [`new-account.ps1`](../../by-hand/windows/new-account.ps1) | Creates the account that runs your program, and nothing else | A scheduled task |
| [`register-task.ps1`](../../by-hand/windows/register-task.ps1) | Creates the task that runs `start.cmd` | A scheduled task |
| [`stop-task.ps1`](../../by-hand/windows/stop-task.ps1) | Stops the program until you start it again | A scheduled task |
| [`update-task.ps1`](../../by-hand/windows/update-task.ps1) | Starts another version of the program, and goes back when it does not answer | A scheduled task |
| [`backup.ps1`](../../by-hand/windows/backup.ps1), [`register-backup.ps1`](../../by-hand/windows/register-backup.ps1) | Copy the data to another server, every night | Both |
| [`production-check.ps1`](../../by-hand/windows/production-check.ps1) | Shows what is still missing for production | Both |
| [`setup.ps1`](../../reverse-proxy/iis/setup.ps1), [`web.config`](../../reverse-proxy/iis/web.config) in `reverse-proxy/iis` | Put IIS with HTTPS in front of the program | Both |

Each script checks everything first, says what it did, and can be run again. `Get-Help .\by-hand\windows\update-task.ps1 -Full` explains its
values.

## Copy your program to the server

For both ways. [How to build it](../deploy/windows-service.md#2-copy-your-program-to-the-server)

**On a second disk, first create a folder for all applications.** Once for each server. A new disk lets every user of the server read everything on
it and create files, so this folder is closed for everybody except administrators and the system. The two numbers in the command stand for them. The
numbers are the same in every language of Windows, and the names are not. The second line makes the administrators the owner, because somebody could
have created this folder before, and an owner can give the rights back:

```powershell
$null = New-Item -ItemType Directory D:\Apps -Force
icacls.exe D:\Apps /setowner '*S-1-5-32-544'
icacls.exe D:\Apps /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
```

**Then the folder of your application, on either disk.** It is closed before anything is in it. This is needed below `C:\Program Files` too: every
user of the server can read what is there, and so can every other program.

```powershell
$null = New-Item -ItemType Directory $app -Force
icacls.exe $app /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
$null = New-Item -ItemType Directory "$app\releases\1.0.0", "$app\data" -Force
```

Each version gets a folder of its own. Windows cannot overwrite a program that runs, and the way back needs the old files:

```powershell
Copy-Item C:\Temp\publish\* "$app\releases\1.0.0" -Recurse -Force
```

Later, the program gets an account of its own, and this account gets its rights. This is who can do what then:

| | Administrators and Windows itself | The account of this program | Other users, and other programs |
|---|---|---|---|
| The program, `releases` | Own it, and can change it | Can read it, and not change it | Cannot open it |
| The data, `data` | Can read and change it | Can read and change it | Cannot open it |
| The passwords, `secrets.json` or `settings.env` | Can read and change them | Can read them | Cannot open the file |
| The log of a scheduled task, `logs` | Can read and change it | Writes it | Cannot open it |

A second program on this server gets a folder and an account of its own in the same way. Then neither of them can open the files of the other,
also when somebody breaks into one.

**Why does the program belong to administrators, and not to the account that runs it?** The owner of a file can always change it, also when
the rights say something else, because the owner can change the rights. Somebody who finds a hole in your application can do everything that its
account can do. If this account owned the program, this person could put another one in its place, and that one would still run after every
restart. A program only needs to read its own files, so it loses nothing.

### In detail: the rights

| In the command | Means |
|---|---|
| `/inheritance:r` | Takes away what the folder has from the one above it. Below `C:\Program Files`, that is the right of all users to read |
| `/grant:r` | Gives a right, in the place of one that this account had here before. `/grant` alone adds it |
| `*S-1-5-32-544`, `*S-1-5-18` | The administrators, and Windows itself (`SYSTEM`). Windows knows every account by such a number, the SID. The names are translated: a German Windows calls the first one `Administratoren` |
| `(OI)(CI)` | It counts for all files and folders below as well, also for those that come later |
| `F`, `M`, `RX` | Everything. Read, write and delete. Read, and start a program |

`icacls.exe` with nothing but a folder shows who has a right on it, and changes nothing. After this step, there are only two lines. `(I)` in front of a
right, as you see it for `$app\releases`, means that it comes from the folder above:

```text
PS> icacls.exe $app
D:\Apps\my-app NT AUTHORITY\SYSTEM:(OI)(CI)(F)
               BUILTIN\Administrators:(OI)(CI)(F)
```

## A program that was written as a Windows service

### 1 Create the service

```powershell
$null = New-Service -Name my-app -DisplayName my-app -StartupType Automatic -BinaryPathName "`"$app\releases\1.0.0\MyApp.exe`""
Get-CimInstance Win32_Service -Filter "Name='my-app'" | Invoke-CimMethod -MethodName Change -Arguments @{ StartName = 'NT SERVICE\my-app' } | Select-Object ReturnValue      # 0 is good
```

The quotes inside of the quotes, written as `` `" ``, are important: without them, Windows would try `C:\Program.exe` first when the path begins with
`C:\Program Files`. `NT SERVICE\my-app` is an account
that Windows creates for this service alone. It has no password and few rights. Without the second line, the program would run as the
system, which may do everything.

### 2 Give it its rights

It can read its versions, and write only to `data`. The numbers are the administrators and the system, the same in every language of
Windows:

```powershell
icacls.exe "$app\releases" /grant 'NT SERVICE\my-app:(OI)(CI)RX'
icacls.exe "$app\data" /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' 'NT SERVICE\my-app:(OI)(CI)M'
```

### 3 Settings and passwords

Settings become environment variables of this service, all of them in one command:

```powershell
$settings = 'ASPNETCORE_URLS=http://127.0.0.1:8080', 'ASPNETCORE_FORWARDEDHEADERS_ENABLED=true', "DATA_FOLDER=$app\data", "SECRETS_FILE=$app\secrets.json"
$null = New-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\my-app -Name Environment -PropertyType MultiString -Value $settings -Force
```

- `127.0.0.1` is the address of the server for itself, so nobody else reaches the program there. A reverse proxy, a web server that takes the visitors over
  HTTPS and passes them on, makes it public. See [below](#https).
- `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true` lets ASP.NET Core believe this proxy, which says who the visitor is, and that they came over HTTPS.
- **No passwords here.** Every user of the server can read this place. They go into a file that only the service can read, and into your password
  manager, because the backup of this page does not have them:

```powershell
$file = "$app\secrets.json"
if (-not (Test-Path $file)) { Set-Content $file '{ "ConnectionStrings": { "Default": "" } }' }      # an existing one stays as it is
icacls.exe $file /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' 'NT SERVICE\my-app:R'
```

```powershell
notepad.exe "$app\secrets.json"
```

The program reads this file with the lines from [above](#build-it-and-bring-it-to-the-server).
The working folder of a service is `C:\Windows\System32`. Let the program find its own files with `AppContext.BaseDirectory`.

### 4 Start it, also after a crash

```powershell
sc.exe failure my-app reset= 86400 actions= restart/5000/restart/5000/restart/5000
sc.exe failureflag my-app 1
Start-Service my-app
```

Windows starts it again 5 seconds after a crash. With `failureflag`, an exit code other than 0 counts as a crash too.

**It worked when** it answers under its own account, also after it was killed. `/health` is the
[health check](../prepare-app.md#1-an-address-that-says-whether-it-works) of your application, an address that answers with `200` when it works. It has
none? Then take one that answers without a sign-in, such as `/`, here and below. An update asks the same address, and goes back when it answers with an error.

```powershell
curl.exe -i http://127.0.0.1:8080/health
(Get-CimInstance Win32_Service -Filter "Name='my-app'").StartName      # NT SERVICE\my-app
```

```powershell
Stop-Process -Id (Get-CimInstance Win32_Service -Filter "Name='my-app'").ProcessId -Force
Start-Sleep -Seconds 15
curl.exe -i http://127.0.0.1:8080/health
```

Then restart the server once, and look again before anybody signs in.

### In detail: starting, crashing and stopping

| | What Windows does |
|---|---|
| Start | The service has 30 seconds to answer to the service manager. Otherwise, there is error 1053 |
| Crash | It is started again after 5 seconds (`restart/5000`, in milliseconds). Three are written down, and the last one counts for all later crashes. `reset= 86400` sets the count back after a day without one |
| `Stop-Service` | The service gets the message "stop", and says when it is done. .NET then takes no new requests, finishes the open ones, and has 30 seconds for its background work (`HostOptions.ShutdownTimeout`). [What your program should do](../prepare-app.md#6-it-stops-when-it-is-told-to) |
| Restart of the server | All services together get only some seconds. The first line below shows how many milliseconds. So do not keep work in memory that must not be lost |

```text
Get-ItemPropertyValue HKLM:\SYSTEM\CurrentControlSet\Control WaitToKillServiceTimeout
sc.exe qc my-app                  # the path of its program, how it starts, and its account
sc.exe qfailure my-app            # what happens after a crash
```

The account `NT SERVICE\my-app` is not in the list of users. Windows makes it from the name of the service, and its number starts with `S-1-5-80-`. On the network, it is
the server itself, such as `EXAMPLE\SERVER01$`, like every other service of this kind.

### 5 Update, and go back

Delete `C:\Temp\publish`, and bring the new files there as you did with the first ones. Then copy the new version next to the old one, while that one
still runs:

```powershell
$null = New-Item -ItemType Directory "$app\releases\1.1.0" -Force
Copy-Item C:\Temp\publish\* "$app\releases\1.1.0" -Recurse -Force
```

Then change over:

```powershell
.\by-hand\windows\update-service.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
```

![update-service.ps1 checks, stops the old version, starts the new one and asks it. When a check fails, nothing has changed. When the new version does not answer, the old one starts again](../diagrams/update-windows.png)

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the service, writes the new folder into the path of its program, starts it, and asks this address for up to a minute. **When the new
version does not answer, the old one comes back by itself.** Everything else about the service stays as it is. Does your application have
[two addresses](../prepare-app.md#start-with-one-address-then-add-a-second)? Then take `/health/ready` here.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

### In detail: update-service.ps1

1. **It checks first.** The folder of the version is there and has the program in it, only administrators can change it, and no other service needs this one.
   Only one update runs at a time: the lock is the file `update.lock` in `releases`, and it is gone when the script ends, however it ends.
2. **It stops the service.** After 60 seconds, a service that still runs is ended by force. Then the address must not answer any more. If it does, another
   program answers there, and the check at the end would say nothing.
3. **It changes the path of the service** (`ImagePath` in the registry), and starts it.
4. **It asks the address once a second.** A status below 400 is good, and it follows redirects, also to a page for signing in. So take an address that
   needs no sign-in. One answer may take 5 seconds.
5. **Without a good answer after 60 seconds, it goes back:** errors from the event log, stop, the old path, start, and it asks again. The same happens after Ctrl+C.

A slow start needs more time. The number of seconds is the fourth value: `update-service.ps1 my-app 1.1.0 http://127.0.0.1:8080/health 180`.

### 6 Logs

Windows writes down that a service stopped, and not why. The program has to write its own log. .NET writes to the event log:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager' } -MaxEvents 20 | Where-Object Message -like '*my-app*' | Format-List TimeCreated, Message
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3 } -MaxEvents 20 | Format-List TimeCreated, ProviderName, Message
```

The first command looks at what the service manager says. The numbers of its events (`Id`):

| Number | Means |
|---|---|
| 7000, 7009 | It could not be started, or did not answer in time. The account cannot read the program, or it was not written as a service |
| 7031, 7034 | It ended without being told to. With 7031, Windows starts it again |
| 7023, 7024 | It ended by itself with an error. The number of the error is in the text |

### Remove the service

```powershell
Stop-Service my-app
icacls.exe $app /remove:g 'NT SERVICE\my-app' /T /Q
sc.exe delete my-app
```

The files are still there. This deletes them, **with the data**:

```powershell
Remove-Item $app -Recurse -Force
```

## Any other program

The example is a program in Node.js, which starts with `node server.js`. Install the runtime **for all users, below `C:\Program Files`**. For Node.js, that is
the Windows Installer (`.msi`) from [nodejs.org](https://nodejs.org). For Python, choose "Install Python for all users" in the installer from
[python.org](https://www.python.org). The program cannot see what is installed only for you, and in a folder such as `C:\nodejs` every user could put something
else in its place.
`register-task.ps1` checks that, and refuses `node` without its path: Windows would look for it in every folder of `PATH`.

### 1 Its account, folders and rights

The program gets a local account that runs nothing else. The second line is needed again in every new window:

```powershell
.\by-hand\windows\new-account.ps1 my-app
$account = "$env:COMPUTERNAME\my-app"
```

- **Nobody can sign in with it.** The script gives it a random password and shows it to nobody. Step 4 hands a new one to Task Scheduler, which
  keeps it.
- It is in no group, so it can do no more than any ordinary user. The script adds one right, "Log on as a batch job", which a scheduled task needs.
- **A group policy of your company can set "Log on as a batch job" itself.** Then the policy counts, and not what the script has added. Ask whoever
  looks after it to add this account, or the task does not start.
- The name of a Windows account has at most 20 characters. The name of the task can be longer.

![Two applications on one server, each with an account of its own. An account reads its program, writes its data, and cannot open the files of the other application. When somebody breaks into one, its data and passwords are in danger, and the files of the other application stay safe](../diagrams/own-user-windows.png)

**Why not `LOCAL SERVICE`?** Windows has this account for services with few rights, and many guides take it. But all programs with it are one and
the same account: each of them can read the files and the passwords of all others.

**In a domain, a managed account is the better choice.** Windows changes its password by itself, and it can sign in to SQL Server and to shares
without a password in a file. The local account of this page can do neither. [How to create one](../production/windows.md#4-the-application-and-its-account).
Then leave out `new-account.ps1`, and name it here: `$account = 'EXAMPLE\my-app$'`.

Now the rights. The account can read its folder, and write only to `data` and `logs`:

```powershell
$null = New-Item -ItemType Directory "$app\logs" -Force
icacls.exe $app /grant "${account}:(OI)(CI)RX"
icacls.exe "$app\data" /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' "${account}:(OI)(CI)M"
icacls.exe "$app\logs" /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' "${account}:(OI)(CI)M"
```

This shows what the account may do. `$app` has a line for it with `(RX)`, and the other two have one with `(M)`:

```text
icacls.exe $app
icacls.exe "$app\data"
icacls.exe "$app\logs"
```

**Does your task run as `LOCAL SERVICE` until now?** It goes on working. To give it an account of its own, take steps 1, 2 and 4 again: they keep
your files, and step 4 restarts the program. Then take the old right away: `icacls.exe $app /remove:g '*S-1-5-19' /T /Q`.

### 2 Settings and passwords

One `NAME=value` in each line, without quotes. The program finds them as environment variables. Only administrators and the account of this
program can read the file:

```powershell
$file = "$app\settings.env"
if (-not (Test-Path $file)) { Set-Content $file 'PORT=8080', 'HOST=127.0.0.1', "DATA_FOLDER=$app\data" }      # an existing one stays as it is
icacls.exe $file /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' "${account}:R"
```

Now add the passwords, and keep a copy in your password manager, because the backup of this page does not have them. Letters with accents do not
arrive as they are:

```powershell
notepad.exe "$app\settings.env"
```

`HOST=127.0.0.1` helps only when your program reads it. It should listen on this address: then only this server reaches it, and a reverse
proxy with HTTPS makes it public, see [below](#https).

### 3 The file that starts it

```powershell
$file = "$app\start.cmd"
if (-not (Test-Path $file)) { Copy-Item .\by-hand\windows\start.cmd $file }      # an existing one stays as it is
```

```powershell
notepad.exe "$app\start.cmd"
```

It goes to the folder of the version, reads `settings.env`, starts the program, and writes its output to `logs\output.log`. When the log is
larger than 10 MB at a start, it becomes `output.old.log`. Two lines depend on your application:

- `set VERSION=1.0.0`, when your first version has another number.
- **The last line**, marked with `CHANGE`, when your program is not `node server.js`. `where.exe java` prints the whole path of a program:

| Program | In the place of `"C:\Program Files\nodejs\node.exe" server.js` |
|---|---|
| Java | `"C:\Program Files\...\bin\java.exe" -jar my-app.jar` |
| Python | `"C:\Program Files\Python313\python.exe" -u main.py` |
| .NET | `"C:\Program Files\dotnet\dotnet.exe" MyApp.dll`, and in `settings.env` the lines `ASPNETCORE_URLS=http://127.0.0.1:8080` and `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true` |
| An `.exe` | `.\MyApp.exe` |

Leave `>> "%~dp0logs\output.log" 2>&1` at the end as it is.

### 4 The task

```powershell
.\by-hand\windows\register-task.ps1 my-app "$app\start.cmd" $account
```

It creates a scheduled task that runs `start.cmd` with this account, and starts it. You find it in Task Scheduler under `my-app`:

- It starts with the server, and **every minute** once more. While the program runs, Windows ignores that. After a crash, it is what brings
  the program back. "If the task fails, restart" in Task Scheduler does not do this: it is about tasks that could not be started.
- The defaults of a task are made for small chores. They end it after three days and on battery power, and give it a low priority. The
  script changes these.
- Each time you run the script, the local account gets a new password. So it refuses an account that another task or a service uses, because that
  would not start any more. What your program has encrypted with the password of its account (DPAPI) can
  be lost then. An update and a restart do not change it.

**It worked when** it answers, also after it was killed. After a crash, it takes up to a minute. `/health` is the
[health check](../prepare-app.md#1-an-address-that-says-whether-it-works) of your application, an address that answers with `200` when it works. It has
none? Then take one that answers without a sign-in, such as `/`, here and below. An update asks the same address, and goes back when it answers with an error.

```powershell
curl.exe -i http://127.0.0.1:8080/health
Get-Content "$app\logs\output.log" -Tail 20
```

```powershell
$cmd = Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object CommandLine -like '*\my-app\start.cmd*'
Get-CimInstance Win32_Process -Filter "ParentProcessId=$($cmd.ProcessId)" | Where-Object Name -ne 'conhost.exe' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep -Seconds 75
curl.exe -i http://127.0.0.1:8080/health
```

Then restart the server once, and look again before anybody signs in.

### In detail: the task

Task Scheduler writes down the last result of each task. The number is the exit code of the program, or one of its own:

| Result | Means |
|---|---|
| `267009` | It runs. This is what you want to see here |
| `267011` | It has never run |
| `0` | The program ended without an error. A web application should not do that |
| `1`, or another small number | The exit code of your program, or `start.cmd` did not find `settings.env` or the folder of the version. `logs\output.log` says why |
| `2147943785`, which is `0x80070569` | The account may not "Log on as a batch job": step 1 |

```text
(Get-ScheduledTaskInfo -TaskName my-app).LastTaskResult
(Get-ScheduledTask -TaskName my-app).Principal.UserId          # the account
(Get-ScheduledTask -TaskName my-app).Settings | Format-List MultipleInstances, ExecutionTimeLimit, Priority
```

`MultipleInstances` is `IgnoreNew`: the start of every minute does nothing while the program runs. `ExecutionTimeLimit` is `PT0S`, which means no limit. Task Scheduler
can also write every start and every end into the event log. This is off at first. It costs little, and helps when a task ends in the middle of the night:

```text
wevtutil.exe set-log Microsoft-Windows-TaskScheduler/Operational /enabled:true
```

### 5 Stop and start

```powershell
.\by-hand\windows\stop-task.ps1 my-app
```

"End" in Task Scheduler is not enough: the task would start again within a minute, and what `start.cmd` has started can go on running. The
script switches the task off first, and then ends the program with everything that it has started. It stays off, also after a restart of
the server, until you start it again:

```powershell
$null = Enable-ScheduledTask -TaskName my-app
Start-ScheduledTask -TaskName my-app
```

After a change in `settings.env`, stop it and start it. Change `start.cmd` only while the program is stopped.

### 6 Update, and go back

Delete `C:\Temp\publish`, and bring the new files there as you did with the first ones. Then copy the new version next to the old one, while that one
still runs:

```powershell
$null = New-Item -ItemType Directory "$app\releases\1.1.0" -Force
Copy-Item C:\Temp\publish\* "$app\releases\1.1.0" -Recurse -Force
```

Then change over:

```powershell
.\by-hand\windows\update-task.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
```

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the program, writes the new version into `start.cmd`, starts it, and asks this address for up to a minute. **When the new version does
not answer, the old one comes back by itself**, and you see the last lines of the log. Does your application have
[two addresses](../prepare-app.md#start-with-one-address-then-add-a-second)? Then take `/health/ready` here.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

### In detail: update-task.ps1

It does the same as [`update-service.ps1`](#in-detail-update-serviceps1), with two differences: it changes the line `set VERSION=` in `start.cmd` and not the path of a
service, and it **does not wait for the program at the stop**. `taskkill.exe /T /F` ends the program and everything that it has started at once. So a request that runs at
this moment is cut off, and a file that is being written can be incomplete. Write to a new file first, and rename it when it is complete.

### Remove the task

```powershell
.\by-hand\windows\stop-task.ps1 my-app
Unregister-ScheduledTask -TaskName my-app -Confirm:$false
icacls.exe $app /remove:g $account /T /Q
Remove-LocalUser my-app
```

The last line is only for the account of `new-account.ps1`. The files are still there. This deletes them, **with the data**:

```powershell
Remove-Item $app -Recurse -Force
```

The account also had a profile, the folder `C:\Users\my-app`. Windows can keep it open until the next restart of the server. After that, this deletes it:

```powershell
Get-CimInstance Win32_UserProfile | Where-Object LocalPath -eq 'C:\Users\my-app' | Remove-CimInstance
```

### What this way does not do

With a `service.conf`, the program runs in a scheduled task as well, but a small script stays next to it and looks after it. Without that:

- **A stop cuts the program off** in the middle of its work, also at an update. Your program has to survive that, as it has to survive a power
  failure. The other way sends Ctrl+C first and waits.
- **The log is only put aside at a start.** A program that writes a lot and runs for months needs a log of its own that starts a new
  file every day.
- **After a crash, it is away for up to a minute**, not for some seconds.

If your program is in .NET, the first way is the better one: a service is told to stop, and has time for it.

## HTTPS

Until now, only the server itself reaches the program. IIS, the web server of Windows, comes in front of it: it takes the visitors over HTTPS, and passes their
requests on. A web server in this place is called a reverse proxy.

**You need** Windows Server 2019 or later, and two things that take some days in a company:

| | What it is, and where you get it |
|---|---|
| A name | Where you bought `example.com`, or from whoever manages DNS in your company: an entry of the type `A` for `app.example.com`, with the IP address of the server. DNS is the phone book that turns a name into this address. On your own computer, `Resolve-DnsName app.example.com` shows whether it is there |
| A certificate for this name | A file that proves to browsers that this server is `app.example.com`. Your company or a seller of certificates gives you a `.pfx` file: it holds the certificate and its private key, and has a password. Copy it to the server as `C:\Temp\app.pfx`. Let's Encrypt has free ones, but they end after some weeks, and this page does not renew them by itself |

### 1 Install IIS and two modules

URL Rewrite and Application Request Routing are modules of Microsoft that pass requests on. The files go into the folder of the toolkit, because
only administrators can exchange them there:

```powershell
Install-WindowsFeature Web-Server, Web-WebSockets, Web-Mgmt-Console
$base = 'https://download.microsoft.com/download'
curl.exe -fsSLO "$base/1/2/8/128E2E22-C1B9-44A4-BE2A-5859ED1D4592/rewrite_amd64_en-US.msi"
curl.exe -fsSLO "$base/E/9/8/E9849D6A-020E-47E4-9FD0-A023E99B54EB/requestRouter_amd64.msi"
Get-AuthenticodeSignature rewrite_amd64_en-US.msi, requestRouter_amd64.msi | Select-Object Status, { $_.SignerCertificate.Subject }      # Valid, Microsoft
```

Both have to be `Valid` and from Microsoft. Then:

```powershell
foreach ($file in 'rewrite_amd64_en-US.msi', 'requestRouter_amd64.msi') {
    (Start-Process msiexec.exe "/i $file /quiet /norestart" -Wait -PassThru).ExitCode      # 0 is good, 3010 needs a restart of the server
}
Remove-Item rewrite_amd64_en-US.msi, requestRouter_amd64.msi
```

The first command has also opened the ports 80 and 443 in the firewall of Windows, and created the site `Default Web Site`, which answers for
every name that no other site has. When nobody needs it: `& $env:SystemRoot\System32\inetsrv\appcmd.exe delete site 'Default Web Site'`.

### 2 Import the certificate

It asks for the password of the file:

```powershell
$password = Read-Host 'Password of app.pfx' -AsSecureString
$certificate = Import-PfxCertificate -FilePath C:\Temp\app.pfx -CertStoreLocation Cert:\LocalMachine\My -Password $password
$certificate | Format-List Thumbprint, NotAfter, HasPrivateKey, DnsNameList
```

`HasPrivateKey` has to be `True`, and `DnsNameList` has to name `app.example.com` or `*.example.com`. Write `NotAfter` into the calendar
of the team. Delete `C:\Temp\app.pfx`: it holds the private key.

### 3 Create the site

```powershell
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint $certificate.Thumbprint
```

`-Upstream` is where your program listens. In a new window, take the thumbprint from `Get-ChildItem Cert:\LocalMachine\My`. The script does
three things:

- It creates the site `proxy-app.example.com`, with nothing in its folder but a copy of
  [`web.config`](../../reverse-proxy/iis/web.config). That file sends `http://` to `https://`, refuses uploads over 50 MB, and tells your
  program who the visitor is, whatever the visitor claims. Another limit for uploads? Change it in this file, and run the script again.
- It gives the site the certificate, without TLS 1.0 and 1.1.
- It changes the settings of Application Request Routing. **These count for every site on this server that passes requests on.** When there is
  one already, ask whoever looks after it first. `& $env:SystemRoot\System32\inetsrv\appcmd.exe list config /section:system.webServer/proxy`
  shows what is set now.

### 4 Look at it

On the server. The first line answers with `200`, and the second one with `301` and `Location: https://...`. The third one claims to come
from another address: `6.6.6.6` must not appear in what your program logs about the visitor. The last one shows `127.0.0.1`, and not
`0.0.0.0` or `::`:

```powershell
curl.exe -i --resolve app.example.com:443:127.0.0.1 https://app.example.com/health
curl.exe -sI --resolve app.example.com:80:127.0.0.1 http://app.example.com/health
curl.exe -s -H 'X-Forwarded-For: 6.6.6.6' --resolve app.example.com:443:127.0.0.1 https://app.example.com/
Get-NetTCPConnection -LocalPort 8080 -State Listen | Select-Object LocalAddress
```

On **another** computer, `https://app.example.com` opens in a browser, and nobody gets around IIS:

```powershell
Test-NetConnection app.example.com -Port 8080 | Select-Object TcpTestSucceeded      # False
```

Does your program see every visitor as `127.0.0.1`, or write links with `http://`? Then it does not know yet that it is behind a proxy. In ASP.NET
Core, this is the variable of step 3. For others: [What the application must know](../reverse-proxy.md#what-the-application-must-know).

### 5 Later: only HTTPS

When HTTPS has worked for some days, tell browsers to use nothing else for a year. There is no quick way back, so leave it out until you
are sure. It is the command of step 3 with one word more:

```powershell
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint $certificate.Thumbprint -Hsts
```

### The log of the requests

IIS writes every request into a file, by default below `C:\inetpub\logs\LogFiles` on the disk of Windows. It **never** deletes these files. The first
lines put them next to your program, and the task deletes those that are older than 30 days, every night:

```powershell
$appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
$null = New-Item -ItemType Directory "$app\iis-logs" -Force
& $appcmd set site proxy-app.example.com "/logFile.directory:$app\iis-logs"
$logs = "$app\iis-logs\W3SVC$(& $appcmd list site proxy-app.example.com /text:id)"
$job = @{
    TaskName  = 'my-app-logs'
    Action    = New-ScheduledTaskAction -Execute forfiles.exe -Argument "/p `"$logs`" /m *.log /d -30 /c `"cmd /c del @path`""
    Trigger   = New-ScheduledTaskTrigger -Daily -At '04:00'
    Settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount
}
$null = Register-ScheduledTask @job -Force
```

Task Scheduler shows the result `1` for a night in which there was nothing to delete. `C:\inetpub` itself stays where it is: Microsoft does not
support moving it, and the site in there is only one small file.

### A new certificate

Import the new file as in step 2, and run the command of step 3 again, with `-Hsts` when you have used it before. The site goes on without a
gap.

### Remove the site

```powershell
$appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
& $appcmd delete site proxy-app.example.com
& $appcmd delete apppool proxy-app.example.com
netsh.exe http delete sslcert hostnameport=app.example.com:443
Remove-Item C:\inetpub\proxy-app.example.com -Recurse
Unregister-ScheduledTask -TaskName my-app-logs -Confirm:$false
```

The settings for the whole server stay, because other sites can need them, and so do the modules and the certificate.

## A backup every night

**You need a share**: a folder on another server that this one reaches over the network, such as `\\backup.example.com\my-app`. Both servers have to
be in the same Windows domain, because the task signs in there with the account of this computer. **You have no domain?** Then use restic, which sends
an encrypted copy to a storage such as S3: [Backup and restore](../production/windows.md#8-backup-and-restore). That job has a small `service.conf` of
its own. Your application needs none for it.

A script copies the folder `data` to the share, as a file for each day. Fourteen are kept, and old ones are deleted only when the new one is complete.
It belongs next to the application, where only administrators can change it. Run it once by hand:

```powershell
Copy-Item .\by-hand\windows\backup.ps1 $app
& "$app\backup.ps1" "$app\data" '\\backup.example.com\my-app'
```

Then every night at 03:30:

```powershell
.\by-hand\windows\register-backup.ps1 my-app "$app\data" '\\backup.example.com\my-app'
```

The task is called `my-app-backup` and runs as the system, which is the account of the computer on the network. Let this one, such as
`EXAMPLE\SERVER01$`, write to the share, and nobody else read it. `-At 02:00` and `-Keep 30` change the time and the number of files. A file
that the program has open cannot be copied, and the backup then fails. It also fails when somebody has put a link to another folder into
`data`. A **database** needs its own backup: let it write one, and copy that file.

**This backup does not help against somebody who has broken into the program.** On the network, a service with an account such as
`NT SERVICE\my-app` is the same account as the task, so it can read and delete these files too. Let the backup server keep older versions
of them, or let it fetch the files itself. The local account of a scheduled task is another one, which the share does not know.

Start the task now, because it has other rights than you, and look at the result:

```powershell
Start-ScheduledTask -TaskName my-app-backup
Start-Sleep -Seconds 30
Get-ScheduledTaskInfo -TaskName my-app-backup | Format-List LastRunTime, LastTaskResult, NextRunTime      # 0 is good, 267009 still runs
```

A backup that nobody has restored is a hope. Do it once now, best on another computer:

```powershell
$newest = Get-ChildItem '\\backup.example.com\my-app' -Filter 20*.zip | Sort-Object Name | Select-Object -Last 1
$null = New-Item -ItemType Directory "$env:TEMP\restored" -Force
& "$env:SystemRoot\System32\tar.exe" -x -f $newest.FullName -C "$env:TEMP\restored"
```

**Nobody gets a message yet when it fails.** With `-Report ADDRESS`, the task calls your monitoring after each success, and the monitoring
complains when no call comes. [Go live on Windows](go-live-windows.md#2-get-a-message-when-something-is-down) sets that up.

To remove the job:

```powershell
Unregister-ScheduledTask -TaskName my-app-backup -Confirm:$false
```

**Another job**, such as a report: copy `register-backup.ps1`, and change the lines from `$arguments` to `Principal`. A job that needs no
share runs with fewer rights as `S-1-5-19` in the place of `S-1-5-18`. Keep the time limit: without one, a run that hangs blocks all later
ones.

## Go live

Delete `C:\Temp\publish`, and `C:\Temp\app.pfx` when it is still there: every user of the server can read this folder.

The program runs, comes back after a crash, and has HTTPS and a backup. For real users, the rest is on the next page: a safe server, a message
when something is down, a restore on another computer, and a check that shows what is still missing. Go on with
**[Go live on Windows](go-live-windows.md)**.

## When it does not start

| You see | Do this |
|---|---|
| Error 1053 at `Start-Service` | The program was not written as a Windows service. Take [the scheduled task](#any-other-program) |
| Error 5, "Access is denied", at `Start-Service` | The account cannot read the folder of the version. Repeat [step 2 of the service](#2-give-it-its-rights), and look at `ReturnValue` in its step 1 |
| `No mapping between account names and security IDs` | The service does not exist yet, or has another name |
| The task ends at once | `logs\output.log` says why. No log? Then its account cannot write to `logs`: repeat [step 1 of the task](#1-its-account-folders-and-rights) |
| The task does not start at all, and Task Scheduler shows the result `0x80070569` | Its account may not "Log on as a batch job". Run `new-account.ps1` again. When that does not help, a group policy sets this right: [step 1 of the task](#1-its-account-folders-and-rights) |
| A path such as `\releases` in an error, or `Cannot bind argument to parameter 'Path'` | `$app` is empty, because the window is a new one. Run the two lines of [Get the toolkit](#get-the-toolkit) again, and the one with `$account` |
| `is not recognized as an internal or external command` in the log | The path of the runtime in `start.cmd` is wrong. `where.exe node` prints it |
| Address already in use, `EADDRINUSE` | Something else has the port: `Get-Process -Id (Get-NetTCPConnection -LocalPort 8080).OwningProcess` |
| 502.3 at `https://` | The program does not answer. Does `curl.exe http://127.0.0.1:8080` work on the server? |
| 500.50 or 500.52 at `https://` | IIS may not replace the headers. Run `setup.ps1` of [HTTPS](#https) again |
| 500.19 at `https://` | A module is missing: [step 1 of HTTPS](#1-install-iis-and-two-modules) |
| Works by hand, but not as a service | It runs without your drives, variables and rights: [Accounts](../windows.md#accounts) |

**What was tested:** a test runs the commands of this page on Windows Server 2025, with a small service in .NET Framework, a program in Node.js, and
IIS in front of a program, apart from those that only show something in the parts "In detail". It does not cover Windows 10 and 11, a restart of the server, a certificate of a real company, and a share on
another server.
