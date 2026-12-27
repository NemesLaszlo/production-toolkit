# Production on Windows Server

From an empty server to an application that runs with few rights, is reached over HTTPS, is backed up and watched. Follow
it from top to bottom. Each step says why it is there, what to do, and how to see that it worked.

The example is an application called `my-app` at `app.example.com`, that listens on port 8080. The commands are for
**PowerShell as administrator** on Windows Server 2025, and work in Windows PowerShell 5.1 and in PowerShell 7.

![Users reach the reverse proxy over HTTPS, the proxy reaches the application on the same server. Backups go to another place, monitoring looks from outside.](../diagrams/production.png)

| Step | Who usually does it | How often |
|---|---|---|
| [1 Before you start](#1-before-you-start) | Whoever plans | Once |
| [2 A safe server](#2-a-safe-server) | Administrator | Once for each server |
| [3 The toolkit](#3-the-toolkit) | Administrator | Once for each server |
| [4 The application and its account](#4-the-application-and-its-account) | Developers and administrator | Once |
| [5 Secrets](#5-secrets) | Administrator | Once, and at every change |
| [6 Install](#6-install) | Administrator | Once by hand, then the pipeline |
| [7 HTTPS with IIS](#7-https-with-iis) | Administrator | Once |
| [8 Backup and restore](#8-backup-and-restore) | Whoever answers for the data | Once, and a test every few months |
| [9 Monitoring](#9-monitoring) | Administrator | Once |
| [10 Update from a pipeline](#10-update-from-a-pipeline) | Developers | Every release |
| [11 Go back](#11-go-back) | Whoever is on call | When needed |
| [12 Updates of the server](#12-updates-of-the-server) | Administrator | Every month |
| [13 Before the first users](#13-before-the-first-users) | Everybody together | Once |

At the end: [what this guide does not decide for you](#what-this-guide-does-not-decide-for-you). Firewall requests, proxies, own
certificates and servers without internet: [In a company](company.md).

## 1 Before you start

**Is it a Linux container?** Then take a Linux server and [Production with Docker](docker.md). Docker Desktop is not
supported on Windows Server, and on Windows 11 it only runs after somebody has signed in.

**Is one server enough?** Yes, when a gap of some seconds at every update is acceptable, and an hour or two when the server
is lost. If not, you need two servers and a load balancer.

You need:

- **Windows Server** with years of updates ahead, best without the desktop (Server Core). Everything below works there.
- **A DNS name** that points at the server.
- **A second place for backups** that does not belong to the same account or domain. Ransomware takes the whole domain.
- **A staging server** that is set up in the same way. Everything below is tried there first.

PowerShell 7 is optional: `winget install --id Microsoft.PowerShell --source winget`. The installed services run with
Windows PowerShell 5.1 in any case, because that is part of Windows. An update of PowerShell 7 ends all programs that
use it, and would take your services with it.

## 2 A safe server

**Updates.** In a domain they come from a group policy, WSUS or Azure Update Manager. On a single server:

```powershell
sconfig        # 5: automatic, 6: install now
```

**The firewall is on, and only administrators reach Remote Desktop.** Replace the network with yours. If your cloud has a
firewall in front of the server, set it up as well.

```powershell
Set-NetFirewallProfile -All -Enabled True -DefaultInboundAction Block
Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Set-NetFirewallRule -RemoteAddress 10.0.0.0/24      # Remote Desktop
```

**Passwords of administrators** are different on each server, so that one stolen password does not open all of them. In a
domain, [Windows LAPS](https://learn.microsoft.com/windows-server/identity/laps/laps-overview) takes care of it.

**It worked when** all three profiles of the firewall are on, Remote Desktop has an address, and the virus scanner is
current:

```powershell
Get-NetFirewallProfile | Select-Object Name, Enabled, DefaultInboundAction
Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Get-NetFirewallAddressFilter | Select-Object RemoteAddress
Get-MpComputerStatus | Select-Object RealTimeProtectionEnabled, AntivirusSignatureLastUpdated
Get-HotFix | Sort-Object InstalledOn | Select-Object -Last 3
```

## 3 The toolkit

Take a fixed commit and not "the newest": then every server has the same files, and you know which ones. On your computer,
`git ls-remote https://github.com/NemesLaszlo/production-toolkit main` prints the newest one, the first 40 characters. Read what you install, because it
runs with all rights, and put it where only administrators can change it:

```powershell
$commit = '0123456789abcdef0123456789abcdef01234567'    # all 40 characters
curl.exe -fsSL -o toolkit.zip "https://github.com/NemesLaszlo/production-toolkit/archive/$commit.zip"
Expand-Archive toolkit.zip $env:TEMP -Force
if (Test-Path 'C:\Program Files\ToolkitScripts') { Move-Item 'C:\Program Files\ToolkitScripts' "C:\Program Files\ToolkitScripts-until-$(Get-Date -Format yyyy-MM-dd-HHmm)" }
Move-Item "$env:TEMP\production-toolkit-$commit" 'C:\Program Files\ToolkitScripts'
Get-ChildItem 'C:\Program Files\ToolkitScripts' -Recurse | Unblock-File
```

Take another folder than `C:\Program Files\production-toolkit`: that is where the installed services are.

**It worked when** this answers without an error:

```powershell
& 'C:\Program Files\ToolkitScripts\toolkit.ps1' status
```

If Windows refuses to run scripts: `Set-ExecutionPolicy RemoteSigned -Scope LocalMachine`.

## 4 The application and its account

![An ordinary program becomes a scheduled task, a program written as a Windows service becomes a service, and a container becomes a task](../diagrams/windows-types.png)

Each version gets a folder of its own, and `service.conf` names the current one. Windows cannot overwrite a program that
runs, and the way back is then a change of one line:

With a second disk, take `D:\Apps\my-app` in the place of `C:\Program Files\my-app` on this page, and the option `-Folder D:\Apps\my-app` for `new`.
Data grows, and a full disk of Windows stops the whole server. [Close `D:\Apps` first](../deploy/windows-service.md#on-a-second-disk).

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0' -Force
Expand-Archive my-app-1.0.0.zip 'C:\Program Files\my-app\releases\1.0.0'
cd 'C:\Program Files\ToolkitScripts'
.\toolkit.ps1 new my-app -Program releases\1.0.0\my-app.exe -Port 8080 -Health /health -Data data
notepad 'C:\Program Files\my-app\service.conf'
```

`new` writes a `service.conf` that explains each of its lines. How to build and start .NET, Node.js, Python and Java:
[Windows service](../deploy/windows-service.md). An ASP.NET Core application can also run [in IIS itself](../deploy/iis.md): step 7 is then part of
its installation. Three lines matter most:

- **It listens on `127.0.0.1`.** Then nobody can get around IIS, even when the firewall has a gap.
- **It writes only to `./data`.** The installer gives its account no other right to write.
- **It has a `HEALTH_URL`.** Without one, the installer cannot tell a working version from one that only started.

**The account.** Without `ACCOUNT`, the installer creates a local account that only this application uses, with a password that nobody knows. That is enough
for an application that stays on this server. For a file share, or for SQL Server without a password, it needs an account that the
domain knows: a **group managed service account**. Nobody knows its password either, and Windows changes it. A domain administrator creates it once:

```powershell
New-ADServiceAccount -Name my-app -DNSHostName my-app.example.com -PrincipalsAllowedToRetrieveManagedPassword 'SERVER01$'
```

Then on the server, with the PowerShell module ActiveDirectory: `Install-ADServiceAccount my-app`, and after that
`Test-ADServiceAccount my-app` has to say `True`. The account needs the right "Log on as a batch job", in
`secpol.msc` under Local Policies, User Rights Assignment, or from a group policy. In `service.conf`:

```ini
ACCOUNT=EXAMPLE\my-app$
```

**It worked when** the check finds nothing. It changes nothing either:

```powershell
cd 'C:\Program Files\ToolkitScripts'
.\toolkit.ps1 check my-app
```

## 5 Secrets

Better than any password is none: with a managed account, SQL Server and file shares know the application by its account.
What is left goes into `my-app.env`, one `NAME=value` in each line, without quotes. `new` has created this file so that only
administrators and SYSTEM can read it. The installer adds the account that it creates for the application:

```powershell
$file = 'C:\Program Files\my-app\my-app.env'
notepad $file
```

An account that you have named in `ACCOUNT` gets this right from you:

```powershell
icacls $file /grant 'EXAMPLE\my-app$:R'
```

By default, every user of the server can read the files below `C:\Program Files`. The first installation closes the folder of your application for
them. The file with the passwords is closed on its own as well, and the installer tells you when it is not, with the command.

Keep the original in the password manager of your team, and never in Git. More: [Secrets](../security.md#secrets).

**It worked when** the check of step 4 prints no `NOTE`.

## 6 Install

```powershell
cd 'C:\Program Files\ToolkitScripts'
.\toolkit.ps1 install my-app
```

The installer creates the task, starts it and waits for `HEALTH_URL`. When something is wrong, it removes everything again.
[How it works](../windows.md#how-it-works)

**It worked when** the program runs under its account, listens only on this server, and comes back when it is killed:

```powershell
.\toolkit.ps1 status my-app
Get-CimInstance Win32_Process -Filter "Name='my-app.exe'" | Invoke-CimMethod -MethodName GetOwner | Select-Object Domain, User
Get-NetTCPConnection -LocalPort 8080 -State Listen | Select-Object LocalAddress      # 127.0.0.1 and not 0.0.0.0 or ::
Stop-Process -Name my-app -Force; Start-Sleep 10; .\toolkit.ps1 status my-app
```

What each right is for: [Hardening](../hardening.md#programs-on-windows). Then restart the server once, and do not sign
in: the application has to answer from another computer.

## 7 HTTPS with IIS

IIS takes care of HTTPS and passes the requests on. It needs two modules from Microsoft:

```powershell
Install-WindowsFeature Web-Server, Web-WebSockets, Web-Mgmt-Console      # in PowerShell 7: run it in powershell.exe
$base = 'https://download.microsoft.com/download'
curl.exe -fsSLO "$base/1/2/8/128E2E22-C1B9-44A4-BE2A-5859ED1D4592/rewrite_amd64_en-US.msi"
curl.exe -fsSLO "$base/E/9/8/E9849D6A-020E-47E4-9FD0-A023E99B54EB/requestRouter_amd64.msi"
Get-AuthenticodeSignature *.msi | Select-Object Path, Status, { $_.SignerCertificate.Subject }      # Valid, Microsoft
foreach ($file in 'rewrite_amd64_en-US.msi', 'requestRouter_amd64.msi') { Start-Process msiexec.exe "/i $file /quiet /norestart" -Wait }
Remove-Website 'Default Web Site'      # only when nothing uses it
```

**The certificate** from your company, as a `.pfx` file:

```powershell
$password = Read-Host -AsSecureString
$certificate = Import-PfxCertificate -FilePath app.pfx -CertStoreLocation Cert:\LocalMachine\My -Password $password
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint $certificate.Thumbprint
```

Write the end of the certificate into the calendar of the team, or let the monitoring of step 9 watch it. For the next one,
the last two lines are enough.

**For a public name, Let's Encrypt** renews itself. [win-acme](https://www.win-acme.com) gets the certificate and starts
`setup.ps1` after every renewal:

```powershell
.\wacs.exe --source manual --host app.example.com --store certificatestore --certificatestore My `
  --installation script --script 'C:\Program Files\ToolkitScripts\reverse-proxy\iis\setup.ps1' `
  --scriptparameters "-ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint {CertThumbprint}" `
  --accepttos --emailaddress you@example.com
```

**It worked when** HTTP leads to HTTPS, old TLS is refused, and port 8080 cannot be reached. Run this on **another**
computer:

```powershell
curl.exe -sI http://app.example.com                          # 301, Location: https://app.example.com/
curl.exe -sI https://app.example.com
curl.exe -s --tls-max 1.1 https://app.example.com            # nothing, the connection is refused
Test-NetConnection app.example.com -Port 8080                # TcpTestSucceeded: False
```

**The log of the requests** is in `C:\inetpub\logs\LogFiles`, on the disk of Windows, and IIS never deletes it. With a second disk, put it there:

```powershell
$null = New-Item -ItemType Directory D:\Apps\my-app\iis-logs -Force
& "$env:SystemRoot\System32\inetsrv\appcmd.exe" set site proxy-app.example.com /logFile.directory:D:\Apps\my-app\iis-logs
```

On either disk, [a task](../by-hand/windows-service.md#the-log-of-the-requests) has to delete old files. `C:\inetpub` itself stays where it is:
Microsoft does not support moving it.

What the configuration does: [Reverse proxy](../reverse-proxy.md). When all of this has worked for some days, switch on
`Strict-Transport-Security`: run `setup.ps1` again with `-Hsts`. With win-acme, run the command above again with `-Hsts` in
`--scriptparameters`, otherwise the next renewal switches it off.

## 8 Backup and restore

A backup on the same server is lost together with it, and a backup that nobody has restored is a hope. This one goes to
another place, is encrypted, and is one more `service.conf`. It uses [restic](https://restic.net): download
`restic_..._windows_amd64.zip` from its [releases](https://github.com/restic/restic/releases), and put `restic.exe` into a
folder that is in the PATH of the machine:

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\restic' -Force      # restic.exe goes here
$path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
[Environment]::SetEnvironmentVariable('Path', "$path;C:\Program Files\restic", 'Machine')

Copy-Item 'C:\Program Files\ToolkitScripts\examples\files-backup' 'C:\Program Files\my-app-backup' -Recurse
cd 'C:\Program Files\my-app-backup'
Copy-Item restic.env.example restic.env
icacls restic.env /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
notepad restic.env                                                         # the place, the keys, and a long password
notepad service.conf
```

In `service.conf`, change `NAME` to `my-app-backup`, `--host example` in both places, and the paths behind `backup` to
`../my-app/data ../my-app/service.conf ../my-app/my-app.env`. Leave them relative: a space in a path would split it.

- **Keep a copy of `restic.env` outside of the server.** Without its password, nobody can read the backup, and you cannot
  either.
- **Protect the backup from this server.** Somebody who takes it over finds the keys. Object storage can refuse to delete for
  some weeks (object lock), or keep old versions.
- **SQL Server** has its own backup. Let it write one first (`BACKUP DATABASE`), and back up the file.

```powershell
& 'C:\Program Files\ToolkitScripts\toolkit.ps1' install my-app-backup
& 'C:\Program Files\ToolkitScripts\toolkit.ps1' start my-app-backup      # a run right now
```

**It worked when** the run ended well, and the files come back **on another computer**, with nothing but `restic.env`:

```powershell
& 'C:\Program Files\ToolkitScripts\toolkit.ps1' status my-app-backup     # last exit code 0
Get-Content restic.env | Where-Object { $_ -match '^[A-Z]' } |                   # on the other computer
    ForEach-Object { $name, $value = $_ -split '=', 2; Set-Item "env:$name" $value }
restic restore latest --target restored
```

Then start the application there with the restored data, and measure the time. It is the answer to "how long are we down
when the server is gone?"

## 9 Monitoring

Three questions, and somebody who gets a message when the answer is bad:

| Question | How |
|---|---|
| Does it answer? | A check **from outside** every minute, on `https://app.example.com/health`. It should also warn before the certificate ends |
| Is the server well? | An agent for disk, memory, processor and missing updates. Warn at 80 % of the disk |
| Did the jobs run? | `toolkit.ps1 status my-app-backup` shows the last run and its exit code. Better: a service that expects a message after each run, and complains when none comes |

Restarts hide problems: `toolkit.ps1 status my-app` counts them, and the number should not grow.

**Logs** are in `C:\Program Files\production-toolkit\my-app\logs\service.log`, 60 MB at most. Let the agent of your
log system read this file and the event log, because an intruder deletes both.

**It worked when** a failure on purpose reaches a person. Tell the others before you do it:

```powershell
.\toolkit.ps1 stop my-app      # wait for the message, then: .\toolkit.ps1 start my-app
```

## 10 Update from a pipeline

People who change a server by hand leave no trace, and forget a step. The pipeline should be able to choose the version,
and nothing else: a compromised pipeline then does not mean a compromised server. An agent of the pipeline that runs as
administrator on this server gives away exactly that.

![Commit, build once, staging, approval, backup, production. When the new version fails, the old one runs](../diagrams/delivery.png)

[`pipeline/deploy.ps1`](../../pipeline/deploy.ps1) accepts one version, changes it in `service.conf` and runs the
installer. When the new version does not come up, the old one runs again, and `service.conf` names it again. The way in is the
SSH server of Windows, with a key that may start only this script:

```powershell
Copy-Item 'C:\Program Files\ToolkitScripts\pipeline\deploy.ps1' 'C:\Program Files\my-app\'

Set-Service sshd -StartupType Automatic      # before Windows Server 2025: Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Start-Service sshd
notepad "$env:ProgramData\ssh\sshd_config"   # PasswordAuthentication no, then: Restart-Service sshd

# The key of the pipeline, and the only command that it may run. Put your key in the place of ssh-ed25519 AAAA...
Add-Content "$env:ProgramData\ssh\administrators_authorized_keys" 'restrict,command="powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"C:\Program Files\my-app\deploy.ps1\"" ssh-ed25519 AAAA... pipeline'
icacls "$env:ProgramData\ssh\administrators_authorized_keys" /inheritance:r /grant '*S-1-5-32-544:F' '*S-1-5-18:F'
```

The key works for every account in the group of administrators. Create one named `deploy` in this group, whose
password nobody uses. Without the group, neither the key nor the script works.

The last step of the pipeline is then one line, and its exit code says whether the new version runs:

```bash
ssh deploy@app.example.com 1.1.0
```

When the connection is lost, the update goes on. `deploy.log`, next to `deploy.ps1`, says how it ended.

Open port 22 in the firewall only for the pipeline. The files of a new version have to be in
`C:\Program Files\my-app\releases\1.1.0` before that. `deploy.ps1` does not know where yours come from: add the lines that
download them from your package registry and check their checksum. Store the host key of the server in the pipeline, and let production wait for the approval of a second person.

**It worked when** a normal version installs, a broken one leaves the old one running, and everything else is refused:

```bash
ssh deploy@app.example.com 1.1.0                   # my-app is running
ssh deploy@app.example.com whoami                  # ERROR: 'whoami' is not a version
```

## 11 Go back

When the new version does not start, there is nothing to do: the installer has put the old one back. When it starts and is
wrong, install the old one:

```powershell
cd 'C:\Program Files\ToolkitScripts'
.\toolkit.ps1 history my-app            # which versions ran
.\toolkit.ps1 update my-app 1.0.0
```

This brings the program back, and not the data. When the new version has changed the database, the old one may not be able
to read it. Make a backup before such an update, and see [What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

**It worked when** you have done it once in staging, with the version that is in production now.

## 12 Updates of the server

Windows needs a restart about once a month. Plan an hour for it: staging first, then production. After the restart, the
address must answer without anybody signing in. The toolkit does not have to be updated for installed services to run.

## 13 Before the first users

Every line has a command that proves it. A line without a proof is not done. Many of them are checked by one command, which also says how
to repair what it finds:

```powershell
.\toolkit.ps1 audit my-app
```

| Done when | Proof |
|---|---|
| The firewall is on | `Get-NetFirewallProfile` says `True` three times |
| Only 80 and 443 are open to everybody | `nmap -Pn app.example.com` from another network |
| The application is no administrator | `GetOwner` from step 6 |
| Other users can neither change nor read it | `icacls 'C:\Program Files\my-app'` shows only administrators, SYSTEM and the account of the application |
| Nobody else can read the secrets | `icacls 'C:\Program Files\my-app\my-app.env'` |
| It listens only on this server | `Get-NetTCPConnection -LocalPort 8080 -State Listen` |
| HTTPS works, and HTTP leads to it | `curl.exe -sI` in step 7 |
| Somebody knows when the certificate ends | A warning in the monitoring, tested with a limit of 1000 days |
| It comes back after a restart | `Restart-Computer`, then the address answers before anybody signs in |
| A bad version does no harm | `deploy.ps1` with a broken version in staging ends with exit code 1, and the old one answers |
| The backup can be restored | A restore on another computer that is not older than three months |
| The backup survives an intruder | The storage refuses to delete with the keys from `restic.env` |
| An alert reaches a person | The failure on purpose in step 9 |
| It holds the expected load | A load test in staging |
| Somebody is responsible | The names, and what to do for each alert, are written down where the person on call finds them |

## What this guide does not decide for you

It leads to a solid setup for one application on one server. It does not replace the rules of your company. Still open, and
yours to decide:

- **How long it may be down, and how much data may be lost.** One server means one place where everything can fail.
- **Compliance**: the security baselines of Microsoft or the CIS Benchmarks, BitLocker, audit policies, how long logs are
  kept, penetration tests.
- **Which programs may run**, with App Control for Business. Test it with the toolkit first: the installer checks a password
  with a few lines of compiled code, and skips this check where that is not allowed.
- **Who may administer**: separate accounts, only from certain computers, with a second factor.
- **Protection of the public entrance** against overload attacks and bots, usually a service in front of the server.

What was tested, and how: [Tests](../design.md#tests). A managed service account, win-acme and a real certificate need a
domain or a public name and are not part of the automatic tests.
