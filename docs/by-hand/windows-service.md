# Deploy on Windows

A program that starts with the server, before anybody signs in, runs with few rights and comes back after a crash. You do every step
yourself and see what it does. Short steps are commands. For the longer ones, there are ready files and small scripts in the folder
[`by-hand/windows`](../../by-hand/windows). About 30 minutes, and 20 more for HTTPS.

This page and the next one, [Go live on Windows](go-live-windows.md), together lead to production: here the program gets its account, HTTPS and a
backup, and there the server becomes safe, somebody gets a message when something is down, and a check shows what is missing.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Windows service](../deploy/windows-service.md).

**You need** Windows Server or Windows 10 or 11, and administrator rights. The example is called `my-app` and listens on port 8080 of
this server: use your own names. The files of version 1.0.0 are in `C:\Temp\publish` on the server.

There are two ways, and your program decides which one:

| Your program | Way |
|---|---|
| Was written as a Windows service, for example with `AddWindowsService()` in .NET | [A Windows service](#a-program-that-was-written-as-a-windows-service) |
| Anything else: Node.js, Java, Python, an ordinary `.exe` | [A scheduled task](#any-other-program) |

Windows only accepts a program as a service when it answers to the service manager. Any other program ends in error 1053, so a scheduled
task that starts with the server runs it.

![IIS takes the requests over HTTPS and passes them to your program on port 8080. A program written as a Windows service is started by Windows with an account of its own, and any other program by a scheduled task as LOCAL SERVICE](../diagrams/by-hand-windows.png)

## Get the toolkit

Run everything in **Windows PowerShell**, opened with "Run as administrator":

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub, unpack it, and move the folder `production-toolkit-main` in it to this path. When Windows refuses to run the scripts, run these two in this folder:
`Get-ChildItem -Recurse -Include *.ps1 | Unblock-File` and `Set-ExecutionPolicy RemoteSigned -Scope LocalMachine`.

All commands below are run from this folder. In a new window, go there first:

```powershell
cd 'C:\Program Files\ToolkitScripts'
```

| File | What it does | For |
|---|---|---|
| [`update-service.ps1`](../../by-hand/windows/update-service.ps1) | Starts another version of a service, and goes back when it does not answer | A Windows service |
| [`start.cmd`](../../by-hand/windows/start.cmd) | Starts your program with its settings, and writes its log. **The only file that you change** | A scheduled task |
| [`register-task.ps1`](../../by-hand/windows/register-task.ps1) | Creates the task that runs `start.cmd` | A scheduled task |
| [`stop-task.ps1`](../../by-hand/windows/stop-task.ps1) | Stops the program until you start it again | A scheduled task |
| [`update-task.ps1`](../../by-hand/windows/update-task.ps1) | Starts another version of the program, and goes back when it does not answer | A scheduled task |
| [`backup.ps1`](../../by-hand/windows/backup.ps1), [`register-backup.ps1`](../../by-hand/windows/register-backup.ps1) | Copy the data to another server, every night | Both |
| [`production-check.ps1`](../../by-hand/windows/production-check.ps1) | Shows what is still missing for production | Both |
| [`setup.ps1`](../../reverse-proxy/iis/setup.ps1), [`web.config`](../../reverse-proxy/iis/web.config) in `reverse-proxy/iis` | Put IIS with HTTPS in front of the program | Both |

Each script checks everything first, says what it did, and can be run again. `Get-Help .\by-hand\windows\update-task.ps1 -Full` explains its
values.

## Copy your program to the server

For both ways. Each version gets a folder of its own. Windows cannot overwrite a program that runs, and the way back needs the old
files. [How to build it](../deploy/windows-service.md#2-copy-your-program-to-the-server)

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0', 'C:\Program Files\my-app\data' -Force
Copy-Item C:\Temp\publish\* 'C:\Program Files\my-app\releases\1.0.0' -Recurse
```

Below `C:\Program Files`, only administrators can change files. In a new folder directly below `C:\`, every user can, and could change
what the server runs.

## A program that was written as a Windows service

### 1 Create the service

```powershell
$null = New-Service -Name my-app -DisplayName my-app -StartupType Automatic -BinaryPathName '"C:\Program Files\my-app\releases\1.0.0\MyApp.exe"'
Get-CimInstance Win32_Service -Filter "Name='my-app'" | Invoke-CimMethod -MethodName Change -Arguments @{ StartName = 'NT SERVICE\my-app' } | Select-Object ReturnValue      # 0 is good
```

The quotes inside of the quotes are important: without them, Windows would try `C:\Program.exe` first. `NT SERVICE\my-app` is an account
that Windows creates for this service alone. It has no password and few rights. Without the second line, the program would run as the
system, which may do everything.

### 2 Give it its rights

It can read its versions, and write only to `data`. The numbers are the administrators and the system, the same in every language of
Windows:

```powershell
icacls.exe 'C:\Program Files\my-app\releases' /grant 'NT SERVICE\my-app:(OI)(CI)RX'
icacls.exe 'C:\Program Files\my-app\data' /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' 'NT SERVICE\my-app:(OI)(CI)M'
```

### 3 Settings and passwords

Settings become environment variables of this service, all of them in one command:

```powershell
$settings = 'ASPNETCORE_URLS=http://127.0.0.1:8080', 'DATA_FOLDER=C:\Program Files\my-app\data', 'SECRETS_FILE=C:\Program Files\my-app\secrets.json'
$null = New-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\my-app -Name Environment -PropertyType MultiString -Value $settings -Force
```

- `127.0.0.1`: only this server reaches it. A reverse proxy with HTTPS makes it public, see [below](#https).
- **No passwords here.** Every user of the server can read this place. They go into a file that only the service can read:

```powershell
$file = 'C:\Program Files\my-app\secrets.json'
if (-not (Test-Path $file)) { Set-Content $file '{ "ConnectionStrings": { "Default": "" } }' }      # an existing one stays as it is
icacls.exe $file /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' 'NT SERVICE\my-app:R'
```

```powershell
notepad.exe 'C:\Program Files\my-app\secrets.json'
```

The program has to load this file. In .NET, that is one line:

```csharp
builder.Configuration.AddJsonFile(Environment.GetEnvironmentVariable("SECRETS_FILE")!);
```

The working folder of a service is `C:\Windows\System32`. Let the program find its own files with `AppContext.BaseDirectory`.

### 4 Start it, also after a crash

```powershell
sc.exe failure my-app reset= 86400 actions= restart/5000/restart/5000/restart/5000
sc.exe failureflag my-app 1
Start-Service my-app
```

Windows starts it again 5 seconds after a crash. With `failureflag`, an exit code other than 0 counts as a crash too.

**It worked when** it answers under its own account, also after it was killed. `/health` is an example here and below: take an address of your
application that answers with `200` without a sign-in, such as `/`. An update asks the same address, and goes back when it answers with an error.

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

### 5 Update, and go back

Copy the new version next to the old one, while that one still runs:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item C:\Temp\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse
```

Then change over:

```powershell
.\by-hand\windows\update-service.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
```

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the service, writes the new folder into the path of its program, starts it, and asks this address for up to a minute. **When the new
version does not answer, the old one comes back by itself.** Everything else about the service stays as it is.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

### 6 Logs

Windows writes down that a service stopped, and not why. The program has to write its own log. .NET writes to the event log:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager' } -MaxEvents 20 | Where-Object Message -like '*my-app*' | Format-List TimeCreated, Message
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3 } -MaxEvents 20 | Format-List TimeCreated, ProviderName, Message
```

### Remove the service

```powershell
Stop-Service my-app
icacls.exe 'C:\Program Files\my-app' /remove:g 'NT SERVICE\my-app' /T /Q
sc.exe delete my-app
```

The files are still there. This deletes them, **with the data**:

```powershell
Remove-Item 'C:\Program Files\my-app' -Recurse -Force
```

## Any other program

The example is a program in Node.js, which starts with `node server.js`. Install the runtime **for all users, below `C:\Program Files`**: the
program cannot see what is installed only for you, and in a folder such as `C:\nodejs` every user could put something else in its place.
`register-task.ps1` checks that, and refuses `node` without its path: Windows would look for it in every folder of `PATH`.

### 1 Folders and rights

The program runs as `LOCAL SERVICE`, an account of Windows with few rights. Its number is `S-1-5-19`, in every language of Windows. It can
read its folder, and write only to `data` and `logs`:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\logs' -Force
icacls.exe 'C:\Program Files\my-app' /grant '*S-1-5-19:(OI)(CI)RX'
icacls.exe 'C:\Program Files\my-app\data' /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-19:(OI)(CI)M'
icacls.exe 'C:\Program Files\my-app\logs' /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-19:(OI)(CI)M'
```

All services that run as `LOCAL SERVICE` can read each other's files. When that matters, take a
[managed account](../production/windows.md#4-the-application-and-its-account).

### 2 Settings and passwords

One `NAME=value` in each line, without quotes. The program finds them as environment variables. Only administrators can read the file, and
what runs as `LOCAL SERVICE`: this program, and every other one with this account:

```powershell
$file = 'C:\Program Files\my-app\settings.env'
if (-not (Test-Path $file)) { Set-Content $file 'PORT=8080', 'HOST=127.0.0.1', 'DATA_FOLDER=C:\Program Files\my-app\data' }      # an existing one stays as it is
icacls.exe $file /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' '*S-1-5-19:R'
```

Now add the passwords. Letters with accents do not arrive as they are:

```powershell
notepad.exe 'C:\Program Files\my-app\settings.env'
```

`HOST=127.0.0.1` helps only when your program reads it. It should listen on this address: then only this server reaches it, and a reverse
proxy with HTTPS makes it public, see [below](#https).

### 3 The file that starts it

```powershell
$file = 'C:\Program Files\my-app\start.cmd'
if (-not (Test-Path $file)) { Copy-Item .\by-hand\windows\start.cmd $file }      # an existing one stays as it is
```

```powershell
notepad.exe 'C:\Program Files\my-app\start.cmd'
```

It goes to the folder of the version, reads `settings.env`, starts the program, and writes its output to `logs\output.log`. When the log is
larger than 10 MB at a start, it becomes `output.old.log`. Two lines depend on your application:

- `set VERSION=1.0.0`, when your first version has another number.
- **The last line**, marked with `CHANGE`, when your program is not `node server.js`. `where.exe java` prints the whole path of a program:

| Program | In the place of `"C:\Program Files\nodejs\node.exe" server.js` |
|---|---|
| Java | `"C:\Program Files\...\bin\java.exe" -jar my-app.jar` |
| Python | `"C:\Program Files\Python313\python.exe" -u main.py` |
| .NET | `"C:\Program Files\dotnet\dotnet.exe" MyApp.dll`, and `ASPNETCORE_URLS=http://127.0.0.1:8080` in `settings.env` |
| An `.exe` | `.\MyApp.exe` |

Leave `>> "%~dp0logs\output.log" 2>&1` at the end as it is.

### 4 The task

```powershell
.\by-hand\windows\register-task.ps1 my-app 'C:\Program Files\my-app\start.cmd'
```

It creates a scheduled task that runs `start.cmd` as `LOCAL SERVICE`, and starts it. You find it in Task Scheduler under `my-app`:

- It starts with the server, and **every minute** once more. While the program runs, Windows ignores that. After a crash, it is what brings
  the program back. "If the task fails, restart" in Task Scheduler does not do this: it is about tasks that could not be started.
- The defaults of a task are made for small chores. They end it after three days and on battery power, and give it a low priority. The
  script changes these.

**It worked when** it answers, also after it was killed. After a crash, it takes up to a minute. `/health` is an example here and below: take an
address of your application that answers with `200` without a sign-in, such as `/`. An update asks the same address, and goes back when it
answers with an error.

```powershell
curl.exe -i http://127.0.0.1:8080/health
Get-Content 'C:\Program Files\my-app\logs\output.log' -Tail 20
```

```powershell
$cmd = Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object CommandLine -like '*\my-app\start.cmd*'
Get-CimInstance Win32_Process -Filter "ParentProcessId=$($cmd.ProcessId)" | Where-Object Name -ne 'conhost.exe' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep -Seconds 75
curl.exe -i http://127.0.0.1:8080/health
```

Then restart the server once, and look again before anybody signs in.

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

Copy the new version next to the old one, while that one still runs:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item C:\Temp\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse
```

Then change over:

```powershell
.\by-hand\windows\update-task.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
```

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the program, writes the new version into `start.cmd`, starts it, and asks this address for up to a minute. **When the new version does
not answer, the old one comes back by itself**, and you see the last lines of the log.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

### Remove the task

```powershell
.\by-hand\windows\stop-task.ps1 my-app
Unregister-ScheduledTask -TaskName my-app -Confirm:$false
```

The files are still there. This deletes them, **with the data**:

```powershell
Remove-Item 'C:\Program Files\my-app' -Recurse -Force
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

Until now, only the server itself reaches the program. IIS in front of it takes care of HTTPS, and passes the requests on. You need
Windows Server 2019 or later, your certificate as a `.pfx` file, here `C:\Temp\app.pfx`, and `app.example.com` has to lead to this server.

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

Your program has to be told that it is behind a proxy, or it sees every visitor as `127.0.0.1` and writes links with `http://`:
[What the application must know](../reverse-proxy.md#what-the-application-must-know).

### 5 Later: only HTTPS

When HTTPS has worked for some days, tell browsers to use nothing else for a year. There is no quick way back, so leave it out until you
are sure. It is the command of step 3 with one word more:

```powershell
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint $certificate.Thumbprint -Hsts
```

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
```

The settings for the whole server stay, because other sites can need them, and so do the modules and the certificate.

## A job at night

For something that runs once and ends. This one copies the folder `data` to another server, as a file for each day. Fourteen are kept, and old
ones are deleted only when the new one is complete. The script belongs next to the application, where only administrators can change it. Run
it once by hand:

```powershell
Copy-Item .\by-hand\windows\backup.ps1 'C:\Program Files\my-app'
& 'C:\Program Files\my-app\backup.ps1' 'C:\Program Files\my-app\data' '\\backup.example.com\my-app'
```

Then every night at 03:30:

```powershell
.\by-hand\windows\register-backup.ps1 my-app 'C:\Program Files\my-app\data' '\\backup.example.com\my-app'
```

The task is called `my-app-backup` and runs as the system, which is the account of the computer on the network. Let this one, such as
`EXAMPLE\SERVER01$`, write to the share, and nobody else read it. `-At 02:00` and `-Keep 30` change the time and the number of files. A file
that the program has open cannot be copied, and the backup then fails. It also fails when somebody has put a link to another folder into
`data`. A **database** needs its own backup: let it write one, and copy that file.

**This backup does not help against somebody who has broken into the program.** On the network, a service with an account such as
`NT SERVICE\my-app` is the same account as the task, so it can read and delete these files too. Let the backup server keep older versions
of them, or let it fetch the files itself.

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

The program runs, comes back after a crash, and has HTTPS and a backup. For real users, the rest is on the next page: a safe server, a message
when something is down, a restore on another computer, and a check that shows what is still missing. Go on with
**[Go live on Windows](go-live-windows.md)**.

## When it does not start

| You see | Do this |
|---|---|
| Error 1053 at `Start-Service` | The program was not written as a Windows service. Take [the scheduled task](#any-other-program) |
| Error 5, "Access is denied", at `Start-Service` | The account cannot read the folder of the version. Repeat step 2, and look at `ReturnValue` in step 1 |
| `No mapping between account names and security IDs` | The service does not exist yet, or has another name |
| The task ends at once | `logs\output.log` says why. No log? Then `LOCAL SERVICE` cannot write to `logs`: repeat step 1 |
| `is not recognized as an internal or external command` in the log | The path of the runtime in `start.cmd` is wrong. `where.exe node` prints it |
| Address already in use, `EADDRINUSE` | Something else has the port: `Get-Process -Id (Get-NetTCPConnection -LocalPort 8080).OwningProcess` |
| 502.3 at `https://` | The program does not answer. Does `curl.exe http://127.0.0.1:8080` work on the server? |
| 500.50 or 500.52 at `https://` | IIS may not replace the headers. Run `setup.ps1` of [HTTPS](#https) again |
| 500.19 at `https://` | A module of step 1 is missing |
| Works by hand, but not as a service | It runs without your drives, variables and rights: [Accounts](../windows.md#accounts) |

**What was tested:** a test runs every command of this page on Windows Server 2025, with a small service in .NET Framework, a program in Node.js, and
IIS in front of a program. It does not cover Windows 10 and 11, a restart of the server, a certificate of a real company, and a share on
another server.
