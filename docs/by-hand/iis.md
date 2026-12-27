# Deploy to IIS

IIS is the web server of Windows. It takes the requests of your visitors, and hands them to your application or sends them files. This page brings an
ASP.NET Core application, or a site made of files, into IIS: with HTTPS, an account of its own, a folder for each version, and a way back. You do
every step yourself and see what it does. Most steps are commands. For the longer ones, there are small scripts in the folder
[`by-hand/windows`](../../by-hand/windows). About an hour. Is it in Node.js, Java or Python? Then take [Deploy on Windows](windows-service.md), where
IIS stands in front of your program.

This page and the next one, [Go live on Windows](go-live-windows.md), together lead to production: here the application gets its account, HTTPS
and a backup, and there the server becomes safe, somebody gets a message when something is down, and a check shows what is missing.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Windows with IIS](../deploy/iis.md).

The example is called `my-app`, and people open it at `app.example.com`. Use your own names. For a site made of files, read
[this part](#a-site-made-of-files) first: it needs only half of the steps.

**You need**

| | What it is, and where you get it |
|---|---|
| An application that is ready for a server | It says at an address such as `/health` whether it works, and reads its settings from outside. [Prepare your application](../prepare-app.md) shows both, with code |
| A server | Windows Server 2019 or later, from your company or as a virtual machine in a cloud. You work on it with **Remote Desktop**, a program of Windows that shows the screen of the server on your own, with an account that is an administrator there |
| A name | Where you bought `example.com`, or from whoever manages DNS in your company: an entry of the type `A` for `app.example.com`, with the IP address of the server. DNS is the phone book that turns a name into this address. On your own computer, `Resolve-DnsName app.example.com` shows whether it is there |
| A certificate for this name | A file that proves to browsers that this server is `app.example.com`. HTTPS does not work without one. Your company or a seller of certificates gives you a `.pfx` file: it holds the certificate and its private key, and has a password. Let's Encrypt has free ones, but they end after some weeks, and this page does not renew them by itself |
| A database, when your application uses one | One that this server can reach, such as SQL Server in your company or a managed database of a cloud, with its address, a user and a password. This page installs none |

**Bring the files to the server.** Build the application on your computer. `publish` is then a folder with everything that the server needs, also the
`web.config` that tells IIS how to start it:

```text
dotnet publish -c Release -o publish
```

In Remote Desktop, create the folder `C:\Temp` on the server. Copy the folder `publish` on your computer with Ctrl+C, and paste it there with Ctrl+V. Do the same
with the certificate. The commands below expect `C:\Temp\publish` and `C:\Temp\app.pfx`. When your company does not allow copying like this, use a
network share or your pipeline. `C:\Temp` is only for the way: every user of the server can read it, so delete both when you are done.

![Users reach the site over HTTPS. The site leads to the folder of the version that runs, and the application pool runs it with an account of its own. It writes only to the folder data, which is copied to another server every night. IIS writes the log of the requests next to it. All of this is in one folder on a second disk, which other users cannot open](../diagrams/by-hand-iis.png)

## 1 Get the toolkit

Run everything in **Windows PowerShell**, opened with "Run as administrator":

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub, unpack it, and move the folder `production-toolkit-main` in it to this path. When Windows refuses to run the scripts, run these two in this folder:
`Get-ChildItem -Recurse -Include *.ps1 | Unblock-File` and `Set-ExecutionPolicy RemoteSigned -Scope LocalMachine`.

Leave the window open until the end. These three lines come first, also in every new window. `$app` is the folder of your application, and all
commands below use it:

```powershell
cd 'C:\Program Files\ToolkitScripts'
$app = 'D:\Apps\my-app'      # without a second disk: 'C:\Program Files\my-app'
$appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
```

**Which disk?** Best a second one, such as `D:`. Data and logs grow. When they fill the disk of Windows, the whole server stops: no sign-in, no
updates, no other application. On a disk of their own, they only stop this one. Without a second disk, take `C:\Program Files\my-app`. Do not take
a new folder directly below `C:\` as it is: every user of the server can create files in it.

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

Then the **.NET Hosting Bundle** of Microsoft, **after** IIS. It brings the runtime that your application needs, and the module that lets IIS start
it. `10.0` is the version of .NET that your application needs. The file goes into the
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

**It worked when** the list of installed runtimes has `Microsoft.AspNetCore.App` with your version. In a new window:
`& 'C:\Program Files\dotnet\dotnet.exe' --list-runtimes`.

To try all of this on Windows 10 or 11, the first command is another one:

```powershell
Enable-WindowsOptionalFeature -Online -All -FeatureName IIS-WebServerRole, IIS-DefaultDocument, IIS-StaticContent, IIS-HttpErrors, IIS-HttpLogging, IIS-ApplicationInit, IIS-WebSockets, IIS-ManagementConsole
```

### In detail: the features

IIS consists of single features, so that a server only has what it needs. The command above installs these. The last column is where you find them
when you click through "Add Roles and Features" in the Server Manager:

| Feature | What it is for | In the Server Manager, below "Web Server" |
|---|---|---|
| `Web-Server` | IIS itself | The role "Web Server (IIS)" |
| `Web-Static-Content`, `Web-Default-Doc` | Sends files such as pictures, and finds `index.html` when somebody opens `/`. A site made of files needs both | Common HTTP Features |
| `Web-Http-Errors` | Pages of your own for errors. The `web.config` for a [site made of files](#a-site-made-of-files) needs it | Common HTTP Features |
| `Web-Http-Logging` | Writes [the log of the requests](#11-logs) | Health and Diagnostics |
| `Web-AppInit` | Starts the application together with IIS, and not when the first visitor comes. Its full name is Application Initialization | Application Development |
| `Web-WebSockets` | Connections that stay open, for messages from the server to the browser. SignalR and Blazor Server use them | Application Development |
| `Web-Mgmt-Console` | IIS Manager, the window in which you can look at all of this | Management Tools |

**These are not in the command, because most applications do not need them:**

| When | What to add |
|---|---|
| Users sign in with their Windows account, without typing a password | `Web-Windows-Auth`, below "Security". [Windows Authentication](#windows-authentication) |
| Your application has a sign-in page of its own, or sends users to Microsoft, Google or another provider | Nothing. Your application does this itself, and IIS lets everybody through to it |
| The `web.config` has a part `<rewrite>` | [URL Rewrite](https://www.iis.net/downloads/microsoft/url-rewrite) of Microsoft. It is a download, and not a feature of Windows |

### The same with the mouse

The Server Manager installs the same features. Take the command or this way, not both:

1. Open the **Server Manager**, and choose "Manage", then "Add Roles and Features".
2. Click "Next" until **Server Roles**: "Role-based or feature-based installation" and this server are right.
3. Tick **Web Server (IIS)**, and confirm with "Add Features".
4. Click "Next" until **Role Services**. Tick what the first table above names. Its last column says where each one is.
5. Only for users who sign in with their Windows account: tick **Windows Authentication**, below "Security". The rest of that is in
   [Windows Authentication](#windows-authentication).
6. Click "Next", then "Install".

Is IIS installed already? Then there is no page "Role Services". You find the same boxes in step 3, when you open "Web Server (IIS)" and "Web Server".

This shows what is installed:

```text
Get-WindowsFeature Web-* | Where-Object Installed | Format-Table Name, DisplayName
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

The files are in `C:\Temp\publish` now. They get a place where nobody but administrators can change them.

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
user of the server can read what is there, and so can every other application.

```powershell
$null = New-Item -ItemType Directory $app -Force
icacls.exe $app /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
$null = New-Item -ItemType Directory "$app\releases\1.0.0", "$app\data", "$app\logs" -Force
```

Each version gets a folder of its own. That is what makes the way back possible, and no file is locked at an update:

```powershell
Copy-Item C:\Temp\publish\* "$app\releases\1.0.0" -Recurse -Force
```

**`C:\inetpub` stays where it is.** Microsoft does not support moving this folder away: IIS keeps the history of its settings there, and
updates of Windows expect it. It hardly grows by itself. What grows is the site and the log of its requests, and both of them go to `$app`.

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

## 5 Create the application pool

An application pool is a process of IIS, `w3wp.exe`, in which your application runs. It has its own settings and its own account:

```powershell
& $appcmd add apppool /name:my-app /managedRuntimeVersion: /startMode:AlwaysRunning
& $appcmd set apppool my-app /processModel.idleTimeout:00:00:00 /recycling.periodicRestart.time:00:00:00
& $appcmd set apppool my-app /processModel.shutdownTimeLimit:00:00:30
& $appcmd set apppool my-app /processModel.loadUserProfile:true /processModel.setProfileEnvironment:true
```

| Setting | Why |
|---|---|
| A pool of its own | Another application that crashes does not matter, and it gets the account `IIS AppPool\my-app`, which nothing else uses |
| `managedRuntimeVersion` is empty | ASP.NET Core brings its own runtime. This is about the old .NET Framework |
| `AlwaysRunning`, no idle timeout, no restart at a certain time | IIS would stop it after 20 minutes without a visitor, and restart it every 29 hours |
| `shutdownTimeLimit` | It has 30 seconds to [finish its work](../prepare-app.md#6-it-stops-when-it-is-told-to) when the pool stops. After that, IIS ends it |
| `loadUserProfile` | ASP.NET Core keeps the keys of its cookies in the profile. Without them, an update signs everybody out |

### In detail: the pool

- **The account has no entry in the list of users**, and no password. IIS makes it from the name of the pool, and its number starts with `S-1-5-82-`. A new pool
  with the same name is the same account again, with the same rights on files.
- **On the network, it is the server itself**, such as `EXAMPLE\SERVER01$`. SQL Server in a domain can let this account in. But every other pool on this server is
  the same account there. [A managed account](../production/windows.md#4-the-application-and-its-account) keeps them apart also on the network.
- **ASP.NET Core stops by itself in this time.** IIS tells it to stop, it takes no new requests, finishes the open ones, and has 30 seconds for its
  background work too (`HostOptions.ShutdownTimeout`). For more time, raise both limits.
- **When it takes longer, the event log says so:** `exceeded time limits during shut down`, from the source `WAS`.

```text
& $appcmd list apppool my-app /text:state              # Started or Stopped
& $appcmd list wp                                      # the process of each pool that runs
Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WAS' } -MaxEvents 10 | Format-List TimeCreated, Message
```

## 6 Give it its rights

The pool from step 5 has an account of its own, `IIS AppPool\my-app`. Until now, it cannot open the folder either. It gets the right to read its
versions, and to write only to `data`:

```powershell
icacls.exe "$app\releases" /grant 'IIS AppPool\my-app:(OI)(CI)RX'
icacls.exe "$app\data" /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' 'IIS AppPool\my-app:(OI)(CI)M'
```

This is who can do what afterwards. Step 7 sets the passwords, and step 8 the folder for the log:

| | Administrators and Windows itself | The application, as `IIS AppPool\my-app` | Other users, and other applications |
|---|---|---|---|
| The program, `releases` | Own it, and can change it | Can read it, and not change it | Cannot open it |
| The data, `data` | Can read and change it | Can read and change it | Cannot open it |
| The passwords, in the settings of the pool | Can read and change them | Gets its own from IIS when it starts | Cannot read them |
| The log of the requests, `logs` | IIS writes it, as Windows itself | Cannot open it | Cannot open it |

A second application on this server gets a folder and a pool of its own in the same way. Then neither of them can open the files of the other,
also when somebody breaks into one.

![Two applications on one server, each with an account of its own. An account reads its program, writes its data, and cannot open the files of the other application. When somebody breaks into one, its data and passwords are in danger, and the files of the other application stay safe](../diagrams/own-user-windows.png)

**Why does the program belong to administrators, and not to the account that runs it?** The owner of a file can always change it, also when
the rights say something else, because the owner can change the rights. Somebody who finds a hole in your application can do everything that its
account can do. If this account owned the program, this person could put another one in its place, and that one would still run after every
restart. A program only needs to read its own files, so it loses nothing.

### In detail: a way through a closed door

The pool has no right on `$app` itself, and still opens `$app\releases\1.0.0`. Windows looks at the rights of the folder that a program names, and not at
those of the folders above it. The reason is a right with the name "Bypass traverse checking", which every account has as long as no group policy takes it
away. So the pool can open what it has a right on, and cannot list what else is in `$app`.

This shows it. `releases` has a line for the pool with `(RX)`, `data` one with `(M)`, and `logs` has none:

```text
icacls.exe "$app\releases"
icacls.exe "$app\data"
icacls.exe "$app\logs"
```

## 7 Settings and passwords

They become environment variables of the pool: values with a name, which IIS hands to the application when it starts. ASP.NET Core reads them, with `__`
in the place of `:`. Do not change
`appsettings.json` in the folder of the version: the next one does not have your change. A setting that is no secret:

```powershell
.\by-hand\windows\set-pool-variable.ps1 my-app DATA_FOLDER "$app\data"
```

For a password, leave the value out. The script asks for it and shows nothing, so that it is neither on the screen nor in the history of
PowerShell:

```powershell
.\by-hand\windows\set-pool-variable.ps1 my-app ConnectionStrings__Default
```

Run it again to change a value. This takes one away: `& $appcmd set apppool my-app "/-environmentVariables.[name='DATA_FOLDER']"`

**Who can read them:** the application itself, and every administrator. They are in plain text in
`C:\Windows\System32\inetsrv\config\applicationHost.config`, and in the copies that IIS keeps in `C:\inetpub\history`. Other users and other
pools cannot read these files. Whoever gets a backup of the whole server can. Keep the original in the password manager of your
team. Better than any password is none: with a [managed account](../production/windows.md#4-the-application-and-its-account), SQL Server
knows the application by its account.

## 8 Create the site

The site connects three things: the name that visitors type, the folder of the version, and the pool that runs it:

```powershell
& $appcmd add site /name:my-app "/physicalPath:$app\releases\1.0.0" /bindings:http/*:80:app.example.com
& $appcmd set site my-app "/logFile.directory:$app\logs"
& $appcmd set app my-app/ /applicationPool:my-app /preloadEnabled:true
& $appcmd set config my-app /section:system.webServer/security/authentication/anonymousAuthentication /userName: /commit:apphost
```

- `/bindings` says where the site listens: `http`, on every address of the server (`*`), port 80, for this name. The name lets several sites share the ports 80 and 443.
- `logFile.directory` puts the log of the requests next to the application. IIS would write it to `C:\inetpub\logs\LogFiles`, on the disk of Windows.
- `preloadEnabled` starts the application together with IIS. The first visitor in the morning does not wait.
- The last line lets IIS read files as the identity of the pool, and not as an account that all sites share.

**It worked when** the application answers on the server. The first answer can take some seconds. `/health` is the
[health check](../prepare-app.md#1-an-address-that-says-whether-it-works) of your application, an address that answers with `200` when it works. It has
none? Then take one that answers without a sign-in, such as `/`, here and below. An update asks the same address, and goes back when it answers with an error.

`--resolve` makes curl ask this server, whatever DNS says about the name:

```powershell
curl.exe -i --resolve app.example.com:80:127.0.0.1 http://app.example.com/health
```

## 9 Switch on HTTPS

The first command ties the certificate to the name, and the next ones let the site listen on port 443:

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

### In detail: where the certificate is

IIS does not take the certificate itself. A part of Windows, `HTTP.sys`, accepts the connections, and has a list of its own: for each name and port, the thumbprint
of a certificate. This shows the entry. `Certificate Hash` is the thumbprint:

```text
netsh.exe http show sslcert hostnameport=app.example.com:443
```

That is why a new certificate in step 13 needs `netsh.exe`, and no restart of IIS. The certificate with its key is in the store
`Cert:\LocalMachine\My`, which `certlm.msc` shows in a window.

## 10 Update, and go back

Delete `C:\Temp\publish`, and bring the new files there as you did with the first ones. Then copy the new version next to the old one, while that one
still runs:

```powershell
$null = New-Item -ItemType Directory "$app\releases\1.1.0" -Force
Copy-Item C:\Temp\publish\* "$app\releases\1.1.0" -Recurse -Force
```

It gets the rights of the folder `releases` by itself.

Then change over:

```powershell
.\by-hand\windows\update-site.ps1 my-app 1.1.0 https://app.example.com/health
```

![update-site.ps1 checks, stops the old version, starts the new one and asks it. When a check fails, nothing has changed. When the new version does not answer, the old one starts again](../diagrams/update-windows.png)

Leave the window open until it is done, and do not cut off the output, such as with `| Select-Object -First 5`.
It stops the pool, points the site to the new folder, starts the pool, and asks this address for up to a minute. **When the new version does not
answer, the old one comes back by itself**, and you see what the event log says about it. Visitors get the error 503 for some seconds. The
address has to answer without a sign-in, and it should fail when the application cannot work, for example without its database. Does your application have
[two addresses](../prepare-app.md#start-with-one-address-then-add-a-second)? Then take `/health/ready` here.

To go back later, use the same command with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do). Keep the last three versions, and delete older ones.

In a script of your own, `$LASTEXITCODE` is `0` when the version runs, `1` when it went back, and `2` when nothing was changed.

### In detail: update-site.ps1

1. **It checks first.** The folder of the version is there and not empty, only administrators can change it, the site listens at the address, and nothing else
   runs in its pool. Only one update runs at a time: the lock is the file `update.lock` in `releases`, and it is gone when the script ends, however it ends.
2. **It stops the pool**, and waits for up to 120 seconds. The application has its 30 seconds from step 5. Then the address must not answer any more. If it
   does, another program answers there, and the check at the end would say nothing.
3. **It changes the folder of the site** to `releases\1.1.0`, and starts the pool.
4. **It asks the address once a second**, on this server and not over DNS. A status from 200 to 299 is good. It follows a redirect on this server up to five
   times, but not to another server, such as a page for signing in. One answer may take 5 seconds.
5. **Without a good answer after 60 seconds, it goes back:** what the event log says, stop, the old folder, start, and it asks again. The same happens after Ctrl+C.

A slow start needs more time. The number of seconds is the fourth value: `update-site.ps1 my-app 1.1.0 https://app.example.com/health 180`. And
`& $appcmd list vdir my-app/ /text:physicalPath` shows which version runs.

## 11 Logs

What your application writes to the screen goes nowhere in IIS. .NET also writes its warnings and errors to the event log of Windows. Why an application did not start is in the event log:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'IIS AspNetCore Module V2', '.NET Runtime' } -MaxEvents 10 | Format-List TimeCreated, Message
```

Every request is in a file below `$app\logs`, in the folder `W3SVC` with the number of the site. IIS **never** deletes these
files, and they fill the disk after some months. This task deletes those of this site that are older than 30 days, every night:

```powershell
$logs = "$app\logs\W3SVC$(& $appcmd list site my-app /text:id)"
$job = @{
    TaskName  = 'my-app-logs'
    Action    = New-ScheduledTaskAction -Execute forfiles.exe -Argument "/p `"$logs`" /m *.log /d -30 /c `"cmd /c del @path`""
    Trigger   = New-ScheduledTaskTrigger -Daily -At '04:00'
    Settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount
}
$null = Register-ScheduledTask @job -Force
```

Task Scheduler shows the result `1` for a night in which there was nothing to delete.

### In detail: the log of the requests

There is one file for each day, such as `u_ex261227.log`, and one line for each request. The line that begins with `#Fields:` names the columns. These help
the most:

| Column | What it is |
|---|---|
| `date`, `time` | In UTC, and not in the time of the server |
| `cs-method`, `cs-uri-stem` | What was asked for |
| `c-ip` | The address of the visitor |
| `sc-status`, `sc-substatus` | The answer, such as `500` and `30`. [When it does not start](#when-it-does-not-start) explains some of them |
| `time-taken` | How long it took, in milliseconds |

Windows writes the lines with a delay of up to a minute. `netsh.exe http flush logbuffer` writes them at once. Do you need the output of an application that ends
before it can write to the event log? Start it once by hand in the folder of its version, with the same settings: `dotnet MyApp.dll`.

## 12 A backup every night

**You need a share**: a folder on another server that this one reaches over the network, such as `\\backup.example.com\my-app`. Both servers have to
be in the same Windows domain, because the task signs in there with the account of this computer. **You have no domain?** Then use restic, which sends
an encrypted copy to a storage such as S3: [Backup and restore](../production/windows.md#8-backup-and-restore). That job has a small `service.conf` of
its own. Your application needs none for it.

The folder `data` goes to another server, as a file for each day. Fourteen are kept, and old ones are deleted only when the new one is
complete. The script belongs next to the application, where only administrators can change it. Run it once by hand:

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

Delete `C:\Temp\publish`, and `C:\Temp\app.pfx` when it is still there: every user of the server can read this folder.

The application runs, comes back after a crash, and has HTTPS and a backup. For real users, the rest is on the next page: a safe server, a message
when something is down, a restore on another computer, and a check that shows what is still missing. Go on with
**[Go live on Windows](go-live-windows.md)**.

## Windows Authentication

Your users sign in with their Windows account. Do this only when your users have accounts in the Windows domain of your company, and should be signed in without typing a password. A domain is a
network of Windows computers in which one server, the domain controller, knows all users and computers. Windows Authentication is for the network
of a company. On the internet, Microsoft advises against it.

![The browser asks for a page, and IIS answers 401. The browser gets a ticket for app.example.com from the domain controller and sends it along. IIS checks it, and the application gets the name of the user, never a password](../diagrams/windows-sign-in.png)

**You need** a server that is a member of the domain, and HTTPS from step 9.

**1. Install the feature**, once for each server. In PowerShell 7, run this line in `powershell.exe`:

```powershell
Install-WindowsFeature Web-Windows-Auth
```

With the mouse: the box "Windows Authentication", below "Security" in the [wizard of the Server Manager](#the-same-with-the-mouse).

**2. Switch it on for this site only.** `$appcmd` comes from [step 1](#1-get-the-toolkit):

```powershell
& $appcmd set config my-app -section:system.webServer/security/authentication/windowsAuthentication /enabled:true /commit:apphost
```

With the mouse: open IIS Manager, click your site on the left, open "Authentication", click "Windows Authentication", and then "Enable" on the right.

Leave Anonymous Authentication on as well, although the name sounds wrong. It lets requests through to your application, and your application then
says which pages need a sign-in. Without it, `/health` would need one too, and an update could not ask it.

**3. Tell your application.** Add the package of Microsoft, with the version of .NET that your application uses. Without the number,
you get the package for the newest .NET, which does not fit an older one:

```text
dotnet add package Microsoft.AspNetCore.Authentication.Negotiate --version "10.0.*"
```

Then add this to `Program.cs`. `/me` is only a page to try it, which shows who you are:

```csharp
// before builder.Build()
builder.Services.AddAuthentication(NegotiateDefaults.AuthenticationScheme).AddNegotiate();
builder.Services.AddAuthorization();
// after builder.Build()
app.UseAuthentication();
app.UseAuthorization();
app.MapGet("/me", (HttpContext context) => context.User.Identity!.Name).RequireAuthorization();
```

At the top of the file, it needs `using Microsoft.AspNetCore.Authentication.Negotiate;`. Write `[Authorize]` above each page and
controller that needs a sign-in, or `.RequireAuthorization()` behind an address, as here. Everybody can open the others. Then publish and
[update](#10-update-and-go-back) as always.

**4. Make the name of the site known to the domain.** The browser asks the domain controller for a ticket, a proof of who the user is, which only this
server can read. For that, the domain controller has to know that `app.example.com` is this server. Somebody with the rights for it, usually an
administrator of the domain, runs this once. `SERVER01` is the name of your server:

```text
setspn.exe -S HTTP/app.example.com SERVER01
```

**5. Let the browsers send the account.** Edge and Chrome do this only for sites that they count as a part of the company network. A name with dots,
such as `app.example.com`, often does not count. Whoever manages the computers of your company adds it in a group policy: to the zone "Local
intranet", or to the policy `AuthServerAllowlist`.

**It worked when** a colleague opens `https://app.example.com/me` on a computer of the company and sees their own account, such as `EXAMPLE\anna`,
without a question.

Your users need no right on the folder of the application. IIS reads it as the account of the pool, whoever signs in.

### In detail: Kerberos, NTLM, and what goes wrong

- **There are two ways to prove who you are.** Kerberos uses the ticket of the domain controller. NTLM is older and weaker, and Microsoft is removing
  it from Windows step by step. Without the command of step 4, the domain controller does not know the name, and the browser may fall back to NTLM.
- **Why `SERVER01`, and not the account of the pool?** IIS checks the tickets in the kernel of Windows, as the server itself. That is the default.
  When the same name is registered for two accounts, Kerberos fails. `setspn.exe -S` looks for this first. `setspn.exe -Q HTTP/app.example.com` shows
  who has the name.
- **It works over HTTP/1.1 only.** The browser goes back to it by itself for these requests.
- **A load balancer or proxy in front has to pass on** the headers `WWW-Authenticate` and `Authorization`, and must not share one connection to the
  server between several users.

| You see | Do this |
|---|---|
| The browser asks for a name and a password | The site does not count as a part of the company network. Step 5 |
| It asks again and again, and only in a browser **on the server itself** | Windows refuses to sign in to itself with another name. Try it from another computer |
| HTTP 400, "Request Too Long", for some users only | They are in many groups, and their ticket is larger than what Windows accepts. See below |
| HTTP 500, "No authenticationScheme was specified" | The first line of step 3 is missing in the application |
| HTTP 500 at every address, also `/health`, and in the log "cannot be used on a server that directly supports Windows Authentication" | Windows Authentication is not switched on for this site. Take step 2 before you publish the code of step 3 |

Windows accepts 16 KB for each header and for all of them together. These values are enough for the largest ticket of Windows with its own settings,
which is 48,000 bytes and grows by a third on the way. They count for all sites, and larger ones make it easier to attack the server, so change them
only when users have this problem. Then restart the server:

```text
$http = 'HKLM:\SYSTEM\CurrentControlSet\Services\HTTP\Parameters'
New-ItemProperty $http -Name MaxFieldLength -PropertyType DWord -Value 65534 -Force
New-ItemProperty $http -Name MaxRequestBytes -PropertyType DWord -Value 131072 -Force
```

[Windows Authentication](https://learn.microsoft.com/aspnet/core/security/authentication/windowsauth) and
[the error 400](https://learn.microsoft.com/troubleshoot/developer/webapps/iis/www-authentication-authorization/http-bad-request-response-kerberos) at
Microsoft.

## A site made of files

A built React, Angular or Vue application needs no .NET. Take these steps, and leave the others out:

- **Steps 1 to 3**, without the Hosting Bundle in step 2.
- **Step 4**: copy the folder with `index.html`. The site writes nothing, so the folder `data` stays empty.
- **Step 11**: only the task that deletes old logs.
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
icacls.exe $app /remove:g 'IIS AppPool\my-app' /T /Q
& $appcmd clear config my-app /section:system.webServer/security/authentication/anonymousAuthentication /commit:apphost
& $appcmd delete site my-app
& $appcmd delete apppool my-app
netsh.exe http delete sslcert hostnameport=app.example.com:443
Unregister-ScheduledTask -TaskName my-app-backup, my-app-logs -Confirm:$false
```

A line for something that you have not created, such as the backup, ends in an error that does no harm. The files are still there.
This deletes them, **with the data**:

```powershell
Remove-Item $app -Recurse -Force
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
| HTTP 500.19 with the error `0x80070005`, or HTTP 401.3 | The pool cannot read the folder of the version. Repeat step 6 |
| A path such as `\releases` in an error, or `Cannot bind argument to parameter 'Path'` | `$app` is empty, because the window is a new one. Run the three lines of step 1 again |
| HTTP 404 for everything, or another site | The name in the binding is not the one in the address |
| `No mapping between account names and security IDs` in step 6 | The pool does not exist, or has another name |
| "Access to the path is denied" | It writes outside of `data`. Change the setting, or give it one more folder as in step 6 |
| `SSL Certificate add failed, Error: 1312` in step 9 | The certificate has no private key, or is not in `LocalMachine\My`. Import the `.pfx` again as administrator |
| curl says `CRYPT_E_NO_REVOCATION_CHECK` | It cannot reach the list of your company with the revoked certificates. For this test: `curl.exe --ssl-no-revoke ...` |
| Uploads end with 413 or 404.13 | IIS allows 30 MB. Set `requestLimits maxAllowedContentLength` in the `web.config` of your project |

**What was tested:** a test runs the commands of this page on Windows Server 2025, with a small application, apart from those that only show something
in the parts "In detail". It does not cover Windows 10 and 11, a restart of the server, a certificate of a real company, and a share on another
server. Signing in with a Windows account was tested with an account of the server and NTLM. Steps 4 and 5 of it, and the values for large tickets,
were not, because they need a domain.
