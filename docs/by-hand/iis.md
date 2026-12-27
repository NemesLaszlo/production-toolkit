# Deploy to IIS

An ASP.NET Core application, or a site made of files, in IIS: HTTPS, an identity of its own, a folder for each version, and a way back. You
do every step yourself and see what it does. Most steps are commands. For the longer ones, there are small scripts in the folder
[`by-hand/windows`](../../by-hand/windows). About an hour.

This page and the next one, [Go live on Windows](go-live-windows.md), together lead to production: here the application gets its identity, HTTPS
and a backup, and there the server becomes safe, somebody gets a message when something is down, and a check shows what is missing.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Windows with IIS](../deploy/iis.md).

**You need** Windows Server 2019 or later, administrator rights, and your certificate as a `.pfx` file. The example is called `my-app`,
and people open it at `app.example.com`: use your own names. `app.example.com` has to lead to this server. Ask whoever manages DNS. The files of
version 1.0.0 are in `C:\Temp\publish` on the server, and the certificate is `C:\Temp\app.pfx`.

For a site made of files, read [this part](#a-site-made-of-files) first: it needs only half of the steps.

![Users reach the site over HTTPS. The site leads to the folder of the version that runs, and the application pool runs it with an identity of its own. It writes only to the folder data, which is copied to another server every night](../diagrams/by-hand-iis.png)

## 1 Get the toolkit

Run everything in **Windows PowerShell**, opened with "Run as administrator":

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub, unpack it, and move the folder `production-toolkit-main` in it to this path. When Windows refuses to run the scripts, run these two in this folder:
`Get-ChildItem -Recurse -Include *.ps1 | Unblock-File` and `Set-ExecutionPolicy RemoteSigned -Scope LocalMachine`.

Leave the window open until the end. These two lines come first, also in every new window:

```powershell
cd 'C:\Program Files\ToolkitScripts'
$appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
```

| File in `by-hand/windows` | What it does | Step |
|---|---|---|
| [`set-pool-variable.ps1`](../../by-hand/windows/set-pool-variable.ps1) | Gives the application a setting or a password, without showing it | 7 |
| [`update-site.ps1`](../../by-hand/windows/update-site.ps1) | Starts another version, and goes back when it does not answer | 10 |
| [`backup.ps1`](../../by-hand/windows/backup.ps1) | Copies the data to another server, and deletes old copies | 12 |
| [`register-backup.ps1`](../../by-hand/windows/register-backup.ps1) | Creates the task that runs `backup.ps1` every night | 12 |
| [`production-check.ps1`](../../by-hand/windows/production-check.ps1) | Shows what is still missing for production | 14 |

You do not have to change these files. Each script checks everything first, says what it did, and can be run again.
`Get-Help .\by-hand\windows\update-site.ps1 -Full` explains its values.

## 2 Prepare IIS

Once for each server:

```powershell
Install-WindowsFeature Web-Server, Web-Default-Doc, Web-Static-Content, Web-Http-Errors, Web-Http-Logging, Web-AppInit, Web-WebSockets, Web-Mgmt-Console
```

This opens the ports 80 and 443 in the firewall of Windows, and creates the site `Default Web Site`, which answers for every name that no other
site has. When nobody needs it: `& $appcmd delete site 'Default Web Site'`.

Then the **.NET Hosting Bundle** of Microsoft, **after** IIS. `10.0` is the version of .NET that your application needs. The file goes into the
folder of the toolkit, because only administrators can exchange it there:

```powershell
curl.exe -fsSL -o dotnet-hosting.exe https://aka.ms/dotnet/10.0/dotnet-hosting-win.exe
Get-AuthenticodeSignature .\dotnet-hosting.exe | Select-Object Status, { $_.SignerCertificate.Subject }      # Valid, Microsoft
```

It has to be `Valid` and from Microsoft. Then:

```powershell
(Start-Process .\dotnet-hosting.exe '/install /quiet /norestart' -Wait -PassThru).ExitCode      # 0 is good, 3010 needs a restart of the server
Remove-Item .\dotnet-hosting.exe
```

Restart IIS, so that it finds the new module. This interrupts all sites of the server:

```powershell
net.exe stop was /y
net.exe start w3svc
```

To try all of this on Windows 10 or 11, the first command is another one:

```powershell
Enable-WindowsOptionalFeature -Online -All -FeatureName IIS-WebServerRole, IIS-DefaultDocument, IIS-StaticContent, IIS-HttpErrors, IIS-HttpLogging, IIS-ApplicationInit, IIS-WebSockets, IIS-ManagementConsole
```

## 3 Import the certificate

It asks for the password of the file:

```powershell
$password = Read-Host 'Password of app.pfx' -AsSecureString
$certificate = Import-PfxCertificate -FilePath C:\Temp\app.pfx -CertStoreLocation Cert:\LocalMachine\My -Password $password
$certificate | Format-List Thumbprint, NotAfter, HasPrivateKey, DnsNameList
```

`HasPrivateKey` has to be `True`, and `DnsNameList` has to name `app.example.com` or `*.example.com`. Write `NotAfter` into the calendar
of the team. Delete `C:\Temp\app.pfx`: it holds the private key.

## 4 Copy your application to the server

Each version gets a folder of its own. That is what makes the way back possible, and no file is locked at an update. Build it with
`dotnet publish -c Release -o publish`, and copy the folder `publish` to the server, with its `web.config`. Then:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0', 'C:\Program Files\my-app\data' -Force
Copy-Item C:\Temp\publish\* 'C:\Program Files\my-app\releases\1.0.0' -Recurse
```

Below `C:\Program Files`, only administrators can change files. In a new folder directly below `C:\`, every user can.

## 5 Create the application pool

```powershell
& $appcmd add apppool /name:my-app /managedRuntimeVersion: /startMode:AlwaysRunning
& $appcmd set apppool my-app /processModel.idleTimeout:00:00:00 /recycling.periodicRestart.time:00:00:00
& $appcmd set apppool my-app /processModel.shutdownTimeLimit:00:00:30
& $appcmd set apppool my-app /processModel.loadUserProfile:true /processModel.setProfileEnvironment:true
```

| Setting | Why |
|---|---|
| A pool of its own | Another application that crashes does not matter, and it gets the identity `IIS AppPool\my-app`, which nothing else uses |
| `managedRuntimeVersion` is empty | ASP.NET Core brings its own runtime. This is about the old .NET Framework |
| `AlwaysRunning`, no idle timeout, no restart at a certain time | IIS would stop it after 20 minutes without a visitor, and restart it every 29 hours |
| `shutdownTimeLimit` | It has 30 seconds to finish its work |
| `loadUserProfile` | ASP.NET Core keeps the keys of its cookies in the profile. Without them, an update signs everybody out |

## 6 Give it its rights

It can read its versions, and write only to `data`. The numbers are the administrators and the system, the same in every language of
Windows:

```powershell
icacls.exe 'C:\Program Files\my-app\releases' /grant 'IIS AppPool\my-app:(OI)(CI)RX'
icacls.exe 'C:\Program Files\my-app\data' /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' 'IIS AppPool\my-app:(OI)(CI)M'
```

## 7 Settings and passwords

They become environment variables of the pool. ASP.NET Core reads them, with `__` in the place of `:`. Do not change
`appsettings.json` in the folder of the version: the next one does not have your change. A setting that is no secret:

```powershell
.\by-hand\windows\set-pool-variable.ps1 my-app Data__Folder 'C:\Program Files\my-app\data'
```

For a password, leave the value out. The script asks for it and shows nothing, so that it is neither on the screen nor in the history of
PowerShell:

```powershell
.\by-hand\windows\set-pool-variable.ps1 my-app ConnectionStrings__Default
```

Run it again to change a value. This takes one away: `& $appcmd set apppool my-app "/-environmentVariables.[name='Data__Folder']"`

**Who can read them:** the application itself, and every administrator. They are in plain text in
`C:\Windows\System32\inetsrv\config\applicationHost.config`, and in the copies that IIS keeps in `C:\inetpub\history`. Other users and other
pools cannot read these files. Whoever gets a backup of the whole server can. Keep the original in the password manager of your
team. Better than any password is none: with a [managed account](../production/windows.md#4-the-application-and-its-account), SQL Server
knows the application by its account.

## 8 Create the site

```powershell
& $appcmd add site /name:my-app '/physicalPath:C:\Program Files\my-app\releases\1.0.0' /bindings:http/*:80:app.example.com
& $appcmd set app my-app/ /applicationPool:my-app /preloadEnabled:true
& $appcmd set config my-app /section:system.webServer/security/authentication/anonymousAuthentication /userName: /commit:apphost
```

- The name in the binding lets several sites share the ports 80 and 443.
- `preloadEnabled` starts the application together with IIS. The first visitor in the morning does not wait.
- The last line lets IIS read files as the identity of the pool, and not as an account that all sites share.

**It worked when** the application answers on the server. The first answer can take some seconds. `/health` is an example here and below: take an
address of your application that answers with `200` without a sign-in, such as `/`. An update asks the same address, and goes back when it
answers with an error.

```powershell
curl.exe -i --resolve app.example.com:80:127.0.0.1 http://app.example.com/health
```

## 9 Switch on HTTPS

```powershell
$thumbprint = $certificate.Thumbprint      # in a new window, take it from: Get-ChildItem Cert:\LocalMachine\My
netsh.exe http add sslcert hostnameport=app.example.com:443 certhash=$thumbprint certstorename=MY 'appid={4dc3e181-e14b-4a21-b022-59fc669b0914}' disablelegacytls=enable
if ($LASTEXITCODE -eq 0) {
    & $appcmd set site my-app "/+bindings.[protocol='https',bindingInformation='*:443:app.example.com',sslFlags='1']"
    & $appcmd set config /section:system.applicationHost/sites "/[name='my-app'].hsts.enabled:True" "/[name='my-app'].hsts.max-age:300" "/[name='my-app'].hsts.redirectHttpToHttps:True" /commit:apphost
}
```

- When Windows does not accept the certificate, the rest does not happen: the site would lead everybody to an address that does not answer.
- `disablelegacytls` refuses TLS 1.0 and 1.1 for this name, whatever the rest of the server allows. `appid` is the number of IIS.
- `sslFlags='1'` ties the certificate to the name, so that every site can have its own.
- `redirectHttpToHttps` leads `http://` to `https://`. IIS does that only together with the header `Strict-Transport-Security`: a browser
  then takes HTTPS by itself for `max-age` seconds. Five minutes, so that a mistake does not lock anybody out for long. When HTTPS has
  worked for some weeks, set it to a year: `31536000`.

**It worked when** the first line answers with `200`, and the second one with a redirect to `https://`:

```powershell
curl.exe -i --resolve app.example.com:443:127.0.0.1 https://app.example.com/health
curl.exe -sI --resolve app.example.com:80:127.0.0.1 http://app.example.com/
```

Then open the address in a browser on **another** computer, restart the server once, and look again before anybody signs in.

## 10 Update, and go back

Copy the new version next to the old one, while that one still runs:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item C:\Temp\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse
```

Then change over:

```powershell
.\by-hand\windows\update-site.ps1 my-app 1.1.0 https://app.example.com/health
```

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the pool, leads the site to the new folder, starts the pool, and asks this address for up to a minute. **When the new version does not
answer, the old one comes back by itself**, and you see what the event log says about it. Visitors get the error 503 for some seconds. The
address has to answer without a sign-in, and it should fail when the application cannot work, for example without its database.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do). Keep the last three versions, and delete older ones.

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

## 11 Logs

IIS has no console output. Why an application did not start is in the event log:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'IIS AspNetCore Module V2', '.NET Runtime' } -MaxEvents 10 | Format-List TimeCreated, Message
```

Every request is in a file below `C:\inetpub\logs\LogFiles`, in the folder `W3SVC` with the number of the site. IIS **never** deletes these
files, and they fill the disk after some months. This task deletes those of this site that are older than 30 days, every night:

```powershell
$logs = "C:\inetpub\logs\LogFiles\W3SVC$(& $appcmd list site my-app /text:id)"
$job = @{
    TaskName  = 'my-app-logs'
    Action    = New-ScheduledTaskAction -Execute forfiles.exe -Argument "/p $logs /m *.log /d -30 /c `"cmd /c del @path`""
    Trigger   = New-ScheduledTaskTrigger -Daily -At '04:00'
    Settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount
}
$null = Register-ScheduledTask @job -Force
```

Task Scheduler shows the result `1` for a night in which there was nothing to delete.

## 12 A backup every night

The folder `data` goes to another server, as a file for each day. Fourteen are kept, and old ones are deleted only when the new one is
complete. The script belongs next to the application, where only administrators can change it. Run it once by hand:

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
that the application has open cannot be copied, and the backup then fails. It also fails when somebody has put a link to another folder into
`data`. A **database** needs its own backup: let SQL Server write one (`BACKUP DATABASE`), and copy that file.

**This backup does not help against somebody who has broken into the application.** On the network, an application in IIS is the same account
as the task, so it can read and delete these files too. Let the backup server keep older versions of them, or let it fetch the files itself.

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

## 13 A new certificate

Import the new file as in step 3. Then:

```powershell
$thumbprint = $certificate.Thumbprint
netsh.exe http update sslcert hostnameport=app.example.com:443 certhash=$thumbprint certstorename=MY 'appid={4dc3e181-e14b-4a21-b022-59fc669b0914}' disablelegacytls=enable
```

The site goes on without a gap. **It worked when** the browser shows the new date.

## 14 Go live

The application runs, comes back after a crash, and has HTTPS and a backup. For real users, the rest is on the next page: a safe server, a message
when something is down, a restore on another computer, and a check that shows what is still missing. Go on with
**[Go live on Windows](go-live-windows.md)**.

## A site made of files

A built React, Angular or Vue application needs no .NET. Take these steps, and leave the others out:

- **Steps 1 to 3**, without the Hosting Bundle in step 2.
- **Step 4**: copy the folder with `index.html`. The site writes nothing, so the folder `data` stays empty.
- **Steps 5, 6, 8 and 9** as they are. Ask for `/` in the place of `/health`.
- **Steps 10, 13 and 14**. There is nothing to back up: your project has all of it. In [Go live on Windows](go-live-windows.md), leave out
  the backup in step 2. The restore in step 3 is then a second installation.

When the addresses of the application are not files, such as `/orders/17`, IIS answers 404 after a reload. This `web.config` next to
`index.html` sends `index.html` for them. Put it into your project, so that every version has it:

```xml
<configuration>
  <system.webServer>
    <httpErrors errorMode="Custom" existingResponse="Replace">
      <remove statusCode="404" />
      <error statusCode="404" path="/index.html" responseMode="ExecuteURL" />
    </httpErrors>
  </system.webServer>
</configuration>
```

Everybody can read the files of such a site. A password in them is no secret.

## Remove it

```powershell
icacls.exe 'C:\Program Files\my-app' /remove:g 'IIS AppPool\my-app' /T /Q
& $appcmd clear config my-app /section:system.webServer/security/authentication/anonymousAuthentication /commit:apphost
& $appcmd delete site my-app
& $appcmd delete apppool my-app
netsh.exe http delete sslcert hostnameport=app.example.com:443
Unregister-ScheduledTask -TaskName my-app-backup, my-app-logs -Confirm:$false
```

A line for something that you have not created, such as the backup, ends in an error that does no harm. The files are still there.
This deletes them, **with the data**:

```powershell
Remove-Item 'C:\Program Files\my-app' -Recurse -Force
```

The certificate stays in `Cert:\LocalMachine\My`, and Windows can leave the profile of the pool in `C:\Users\my-app`. In its configuration, IIS
keeps an empty entry `<location path="my-app">`, which does nothing.

## When it does not start

| You see | Do this |
|---|---|
| HTTP 500.19 | The `web.config` needs a module that is not there: install the Hosting Bundle again, **after** IIS |
| HTTP 500.30, or "failed to start" | The application ended at its start. Often a setting or the database is missing. The event log of step 11 says why |
| HTTP 500.31 | The .NET runtime of this version is missing. Install its Hosting Bundle |
| HTTP 503 | The pool is stopped. IIS does that after 5 crashes in 5 minutes. Look at the event log, repair it, then `& $appcmd start apppool my-app` |
| HTTP 404 for everything, or another site | The name in the binding is not the one in the address |
| `No mapping between account names and security IDs` in step 6 | The pool does not exist, or has another name |
| "Access to the path is denied" | It writes outside of `data`. Change the setting, or give it one more folder as in step 6 |
| `SSL Certificate add failed, Error: 1312` in step 9 | The certificate has no private key, or is not in `LocalMachine\My`. Import the `.pfx` again as administrator |
| curl says `CRYPT_E_NO_REVOCATION_CHECK` | It cannot reach the list of your company with the revoked certificates. For this test: `curl.exe --ssl-no-revoke ...` |
| Uploads end with 413 or 404.13 | IIS allows 30 MB. Set `requestLimits maxAllowedContentLength` in the `web.config` of your project |

**What was tested:** a test runs every command of this page on Windows Server 2025, with a small application. It does not cover Windows 10 and
11, a restart of the server, a certificate of a real company, and a share on another server.
