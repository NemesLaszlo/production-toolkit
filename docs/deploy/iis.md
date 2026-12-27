# Windows with IIS

IIS runs your web application itself: an ASP.NET Core application, or a site made of files. It gets HTTPS, an identity of its own, a
folder for each version, and an update that fails is taken back. About 30 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/iis.md).

**You need** Windows Server 2019 or later and administrator rights. The example is called `my-app`, and people open it at
`app.example.com`: use your own names. For a program that is no web application, or one in Node.js, Python or Java, follow
[Windows service](windows-service.md).

![An update: the checks run while the old version still works. Then the versions are exchanged. When the new one does not answer, the old one is started again](../diagrams/update.png)

Is your application ready for a server? [Prepare your application](../prepare-app.md) shows what it needs, such as the address `/health` that the
commands below use.

## 1 Prepare IIS

Once for each server. Open PowerShell with "Run as administrator":

```powershell
Install-WindowsFeature Web-Server, Web-Default-Doc, Web-Static-Content, Web-Http-Errors, Web-AppInit, Web-WebSockets, Web-Mgmt-Console
```

In PowerShell 7, run this line in `powershell.exe`. When something is missing later, `check` prints the command for it.
[What each feature is for, and when you need more](../by-hand/iis.md#in-detail-the-features).
[The same with the mouse](../by-hand/iis.md#the-same-with-the-mouse), in the Server Manager. For users who sign in with their Windows account:
[Windows Authentication](#windows-authentication)

For ASP.NET Core, install the **.NET Hosting Bundle** of your version **after** IIS. It is on the
[download page of .NET](https://dotnet.microsoft.com/download/dotnet), in the row "ASP.NET Core Runtime". Then restart IIS, so that it
finds the new module. This interrupts all sites of the server:

```powershell
net stop was /y; net start w3svc
```

**The certificate** of your company, as a `.pfx` file. The last line prints its thumbprint, which step 4 needs:

```powershell
$password = Read-Host -AsSecureString
$certificate = Import-PfxCertificate -FilePath app.pfx -CertStoreLocation Cert:\LocalMachine\My -Password $password
$certificate.Thumbprint
```

No certificate yet? Leave it out in step 4. The site then uses plain HTTP, which is only good for a first try.

**The name** `app.example.com` has to lead to this server. Ask whoever manages DNS.

## 2 Get the toolkit

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
cd 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub and unpack it there. All commands below are run from this folder. For production, take
[a fixed commit](../production/windows.md#3-the-toolkit).

## 3 Copy your application to the server

Each version gets a folder of its own below `releases`. That is what makes the way back possible.

| Your application | Build it with | What to copy |
|---|---|---|
| ASP.NET Core | `dotnet publish -c Release -o publish` | The folder `publish`, with its `web.config` |
| React, Angular, Vue | `npm run build` | The folder with `index.html` |

Does the server have a second disk? Then read [On a second disk](#on-a-second-disk) first.

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.0.0' -Recurse -Force      # the files that you have copied to the server
```

When the addresses of a single page application are not files, such as `/orders/17`, IIS answers 404 after a reload. This `web.config` next
to `index.html` sends `index.html` for them, without another module. Put it into your project, so that every version has it:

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

A `web.config` with rules for [URL Rewrite](https://www.iis.net/downloads/microsoft/url-rewrite) works too. That is a module of its own, and
the check of step 5 tells you when it is missing.

## 4 Create the settings

```powershell
.\toolkit.ps1 new my-app -Site releases\1.0.0 -HostName app.example.com -Certificate THUMBPRINT -Health /health -Data data
```

- `-Health` is an address that answers without a sign-in when the application works. Without it, `/` is used.
- `-Data` is the only folder that the application can write to. Leave it out when it writes no files.

The result is `C:\Program Files\my-app\service.conf`. These are its lines without the comments:

```ini
NAME=my-app
DESCRIPTION=my-app
TYPE=iis
SITE_FOLDER=./releases/1.0.0
HOST_NAME=app.example.com
CERTIFICATE=0123456789ABCDEF0123456789ABCDEF01234567
WRITABLE_PATH=./data
ENV=DATA_FOLDER=C:\Program Files\my-app\data
ENV_FILE=./my-app.env
HEALTH_URL=https://app.example.com/health
HEALTH_TIMEOUT=60
STOP_TIMEOUT=30
```

`./` is the folder of `service.conf`. [All keys](../configuration.md#typeiis)

**Settings and passwords.** Settings go into `ENV` lines, passwords into `my-app.env`, which only administrators can read. ASP.NET Core
reads both, with `__` in the place of `:`. Do not change `appsettings.json` in the folder of the version: the next one does not have your change.

```powershell
notepad 'C:\Program Files\my-app\my-app.env'      # for example  ConnectionStrings__Default=Server=db;Database=app;...
```

## 5 Check, then install

```powershell
.\toolkit.ps1 check my-app
.\toolkit.ps1 install my-app
```

`check` changes nothing. It looks for the features of IIS, the Hosting Bundle, the certificate and its private key, and for another site
with the same name. When something is wrong, it says what, and which command repairs it.

`install` creates an application pool and a site, both called `my-app`, and waits until `HEALTH_URL` answers. When nothing answers, it
removes them again, or puts the version from before back, and shows the reason from the event log.

The first installation of an ASP.NET Core application also **closes the folder `my-app`**. Until then, every user of the server and every other
application can read what is below `C:\Program Files`. Afterwards, only administrators and the pool of this application can. The files of a site
without a program stay as they are, because everybody can see them in a browser anyway.

**It worked when** the address opens in a browser on **another** computer, and `http://` leads to `https://`.

What it sets up, so that you do not have to click through IIS Manager:

| Setting | Why |
|---|---|
| A pool of its own, without managed code | ASP.NET Core brings its own runtime. Another application that crashes does not matter |
| Always running, no idle timeout, no recycling at a certain time | The first visitor in the morning does not wait, and background work goes on |
| The identity `IIS AppPool\my-app` | It can read its own version, and write only to `WRITABLE_PATH`. No other application uses it, so none can open these files |
| The host name in the binding | Several sites share the ports 80 and 443 |
| TLS 1.2 and 1.3 only, and `http://` leads to `https://` | |

## 6 Update, and go back

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse -Force
.\toolkit.ps1 update my-app 1.1.0
```

The site moves to the new folder, so no file is locked and no `app_offline.htm` is needed. When 1.1.0 does not answer, the site goes
back to 1.0.0, with its settings. To go back later: `.\toolkit.ps1 update my-app 1.0.0`. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

**A new certificate** goes the same way: import it, write its thumbprint into `service.conf`, and run `.\toolkit.ps1 install my-app`.

## 7 Make it ready for production

```powershell
.\toolkit.ps1 audit my-app
```

It prints what is fine, what to fix and how, and what only a person can tell. What is always left to do:

| Step | Guide |
|---|---|
| Updates, firewall and access to the server | [A safe server](../production/windows.md#2-a-safe-server) |
| SQL Server and file shares without a password: `ACCOUNT=EXAMPLE\my-app$` | [A managed account](../production/windows.md#4-the-application-and-its-account) |
| A backup in another place, restored once | [Backup and restore](../production/windows.md#8-backup-and-restore) |
| A message when it is down, and before the certificate ends | [Monitoring](../production/windows.md#9-monitoring) |
| Updates from a pipeline | [Update from a pipeline](../production/windows.md#10-update-from-a-pipeline) |
| Two servers and no gap at an update | [Several servers](../production/several-servers.md) |

## On a second disk

Data and logs grow, and a full disk of Windows stops the whole server. When there is a second disk, such as `D:`, put your applications there. First
create a folder for all of them, once for each server. A new disk lets every user create and change files, so close this folder for everybody except
administrators and the system. The two numbers in the command stand for them in every language of Windows. The second line makes the administrators the
owner, because somebody could have created this folder before, and an owner can give the rights back:

```powershell
$null = New-Item -ItemType Directory D:\Apps -Force
icacls.exe D:\Apps /setowner '*S-1-5-32-544'
icacls.exe D:\Apps /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
```

Then copy your files in step 3 to `D:\Apps\my-app\releases\1.0.0`, and name the folder in step 4:

```powershell
.\toolkit.ps1 new my-app -Folder D:\Apps\my-app -Site releases\1.0.0 -HostName app.example.com -Certificate THUMBPRINT -Health /health -Data data
```

Until it is installed, the toolkit looks for the name only below `C:\Program Files`. So give the folder in the place of the name:

```powershell
.\toolkit.ps1 check D:\Apps\my-app
.\toolkit.ps1 install D:\Apps\my-app
```

From then on, `my-app` is enough for all commands, also for an update.

**The log of the requests** goes next to the application. IIS writes it to `C:\inetpub\logs\LogFiles` otherwise. An update keeps this setting:

```powershell
$null = New-Item -ItemType Directory D:\Apps\my-app\logs -Force
& "$env:SystemRoot\System32\inetsrv\appcmd.exe" set site my-app /logFile.directory:D:\Apps\my-app\logs
```

IIS never deletes these files, on either disk. [A task for that](../by-hand/iis.md#11-logs) works for this site too. `C:\inetpub` itself stays where it
is: Microsoft does not support moving it.

## Windows Authentication

For users who sign in with their Windows account, add the feature and switch it on for this site only:

```powershell
Install-WindowsFeature Web-Windows-Auth
$appcmd = "$env:SystemRoot\System32\inetsrv\appcmd.exe"
& $appcmd set config my-app -section:system.webServer/security/authentication/windowsAuthentication /enabled:true /commit:apphost
```

Leave anonymous access on, and let the application decide which pages need a sign-in. `HEALTH_URL` must answer without one. An installation or
an update keeps this setting. Your users need no right on the folder of the application: IIS reads it as the pool.

The code, the name in the domain and the browsers need a line each as well:
[Windows Authentication](../by-hand/iis.md#windows-authentication), steps 3 to 5.

## When it does not start

`.\toolkit.ps1 logs my-app` shows what the ASP.NET Core module and .NET wrote to the event log.

| You see | Do this |
|---|---|
| HTTP 500.19 | The `web.config` needs a module that is not there: the Hosting Bundle, or URL Rewrite |
| HTTP 500.30, or "failed to start" | The application ended at its start. Often a setting or the database is missing. Start it by hand in its folder to see the message: `dotnet MyApp.dll` |
| HTTP 500.31 | The .NET runtime of this version is missing. Install its Hosting Bundle |
| `leads to https://...` during `install` | `HEALTH_URL` is sent on to a sign-in page. Name an address that answers without one |
| HTTP 503 | The pool is stopped. `.\toolkit.ps1 start my-app` |
| "Access to the path is denied" | It writes outside of its folders. Add `WRITABLE_PATH=./logs` |
| Uploads end with 413 or 404.13 | IIS allows 30 MB. Set `requestLimits maxAllowedContentLength` in the `web.config` of your project |

More: [Troubleshooting](../troubleshooting.md).
