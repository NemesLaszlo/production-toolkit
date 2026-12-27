# Go live on Windows

This page goes on where [Deploy on Windows](windows-service.md) and [Deploy to IIS](iis.md) end: the application runs, is reached over HTTPS, and
has a backup every night. Now the server becomes safe, somebody gets a message when something is down, and you prove that all of it works.
About two hours, and most of that is the restore.

**You need**

- what the other page has set up,
- a second computer to try the restore. A virtual machine that you delete afterwards is enough,
- a monitoring. That is a program on another computer that asks your application again and again, and sends you a message when no answer comes. Step 2 names two.

No other tool is installed on the server.

Run everything in **Windows PowerShell**, opened with "Run as administrator", from the folder of the toolkit. `$app` is the folder of your
application, the same one as on the other page. These two lines come first in every new window:

```powershell
cd 'C:\Program Files\ToolkitScripts'
$app = 'D:\Apps\my-app'      # without a second disk: 'C:\Program Files\my-app'
```

![The page for your platform ends with an application that runs, has HTTPS and a backup. Go live has six steps: a safe server, a message when it is down, the backup comes back on another computer, the check, the first users, and what to do every month](../diagrams/go-live.png)

## 1 Make the server safe

Once for each server.

**Updates.** Most servers are taken over through mistakes that were repaired long ago. In a domain, which is a network of a company where one place manages all
computers, they come from a group policy, WSUS or Azure Update Manager. On a single server, `5` in this menu makes them automatic,
and `6` installs what is missing now:

```powershell
sconfig
```

**The firewall is on, and only administrators reach Remote Desktop.** Remote Desktop shows the screen of the server on your computer. Everybody on the
internet who reaches it can try passwords there, so only your own network may. First, look at what the firewall lets in today. A program that other
computers use, such as a database or an agent of your monitoring, needs a rule in this list, or it cannot be reached after the next step:

```powershell
Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True | Sort-Object DisplayName | Select-Object DisplayName, Profile
```

Do you use Remote Desktop? Then two things have to be right, or the next step locks you out:

- **Remote Desktop is in this list.** If not, the firewall was off until now, and its rule too. Run this first:
  `Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28752'`
- **The network that you allow has the address from which the server sees you.** Over the internet, that is the public address of your office or
  VPN, and not the one of your computer. This shows it. It prints nothing when nobody uses Remote Desktop:

```powershell
Get-NetTCPConnection -LocalPort 3389 -State Established -ErrorAction SilentlyContinue | Select-Object RemoteAddress
```

Then put your network in the place of `10.0.0.0/24`. A single address works too:

```powershell
Set-NetFirewallProfile -All -Enabled True -DefaultInboundAction Block
Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Set-NetFirewallRule -RemoteAddress 10.0.0.0/24      # Remote Desktop
```

**Locked out?** Open the console of the server, in the portal of your cloud or in the hypervisor. There, the second line with `-RemoteAddress Any`
lets everybody in again. Keep your session open until a second one works.

If your cloud has a firewall in front of the server, set it up in the same way: 80 and 443 for everybody, Remote Desktop for your network.

**Passwords of administrators** are different on each server, so that one stolen password does not open all of them. In a domain,
[Windows LAPS](https://learn.microsoft.com/windows-server/identity/laps/laps-overview) takes care of it. Without one, make a long password
for each server, and keep it in the password manager of your team.

**The time** has to be right, or sign-ins and certificates fail:

```powershell
Set-Service W32Time -StartupType Automatic
Start-Service W32Time
```

**It worked when** all three profiles of the firewall are on, Remote Desktop has your network, the newest update is not older than some weeks, and
the time comes from a server and not from `Local CMOS Clock`. That can take some minutes:

```powershell
Get-NetFirewallProfile | Format-Table Name, Enabled, DefaultInboundAction
Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' | Get-NetFirewallAddressFilter | Format-Table RemoteAddress
Get-HotFix | Sort-Object InstalledOn | Select-Object -Last 3 | Format-Table HotFixID, InstalledOn
w32tm.exe /query /source
```

The virus scanner should be on, with signatures from this week. With another one than Microsoft Defender, look there:

```powershell
Get-MpComputerStatus | Select-Object RealTimeProtectionEnabled, AntivirusSignatureLastUpdated
```

### In detail: the firewall

Windows has three sets of rules, called profiles: `Domain`, `Private` and `Public`. The network decides which one counts, and `-All` changes the three
together. `-DefaultInboundAction Block` refuses every connection from outside that no rule allows. The other direction, from the server to outside, stays open.

`'@FirewallAPI.dll,-28752'` is the group of rules for Remote Desktop. It is written like this because the name `Remote Desktop` is translated in every
language of Windows, and this one is not. This shows which rules open a port, and for whom:

```text
Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow | ForEach-Object { "$(($_ | Get-NetFirewallPortFilter).LocalPort)  $(($_ | Get-NetFirewallAddressFilter).RemoteAddress)  $($_.DisplayName)" }
```

A program on port 8080 needs no rule. It listens on `127.0.0.1`, which no other computer reaches, with or without a firewall.

## 2 Get a message when something is down

The server cannot tell you that it is down, so something else has to look:

![On the left your server, with the application, the backup and the disk. On the right the monitoring on another computer. It asks /health every minute, waits for a call after each backup, and gets a number about the disk. When no answer or no call comes, or the disk is more than 80 percent full, you get a mail or a message on your phone](../diagrams/alerts.png)

Your company has a monitoring already? Then ask whoever looks after it for these three things. If not, there are two that you can start with:

- **[Uptime Kuma](https://github.com/louislam/uptime-kuma)** is a free program with a page in the browser. You run it yourself, in Docker, on **another**
  computer, best in another network. Its page shows the command. It answers the first two questions.
- **[healthchecks.io](https://healthchecks.io)** is a service on the internet. You only need an account there. It answers the second question.

| Question | How |
|---|---|
| Does it answer? | A check **from outside** asks `https://app.example.com/health` every minute. Let it warn 14 days before the certificate ends |
| Did the backup run? | The backup calls an address after each success. The monitoring complains when no call comes, also when the server is off |
| Is the disk full? | The agent of your monitoring, with a warning at 80 %. Without an agent, only [step 6](#6-every-month) looks at it, once a month |

**The application.** In Uptime Kuma, create a monitor of the type "HTTP(s)" with the address `https://app.example.com/health`. `/health` is the
[health check](../prepare-app.md#1-an-address-that-says-whether-it-works), an address that answers with `200` when the application works. When it has
`/health/ready` too, take that one: it also notices a database that is down. Then set up where the messages go, such as mail or a chat.

**The backup.** A site made of files has none, so leave this out for one. In Uptime Kuma, create a monitor of the type "Push". In
healthchecks.io, create a check. Both show an address. Let it expect a call every day, and wait two hours longer before it complains. Then create
the task again, with this address:

```powershell
Copy-Item .\by-hand\windows\backup.ps1 $app
.\by-hand\windows\register-backup.ps1 my-app "$app\data" '\\backup.example.com\my-app' -Report 'https://monitoring.example.com/ping/my-app'
Start-ScheduledTask -TaskName my-app-backup
```

Did you use `-At` or `-Keep` before? Then write them here again. Whoever knows the address can report a success, so treat it like a password. When the
monitoring does not answer, the backup counts all the same, and only the message is missing. The server has to reach the address without a
proxy that asks for a password.

**It worked when** the monitoring shows the call after a minute, and the last result is `0`:

```powershell
Get-ScheduledTaskInfo -TaskName my-app-backup | Format-List LastRunTime, LastTaskResult, NextRunTime
```

**No call?** The task shows no text. Run the backup yourself, with the same values. It says `Reported to`, or why the monitoring was not told:

```powershell
& "$app\backup.ps1" "$app\data" '\\backup.example.com\my-app' -Report 'https://monitoring.example.com/ping/my-app'
```

When this works and the task does not, the difference is the account: the task runs as the system, which does not have the proxy settings of your
own account.

**Now fail on purpose.** A monitoring that has never complained is a hope. Tell the others, stop the application, wait until the message reaches a
person, and start it again:

| You have | Stop | Start |
|---|---|---|
| A service | `Stop-Service my-app` | `Start-Service my-app` |
| A scheduled task | `.\by-hand\windows\stop-task.ps1 my-app` | `Enable-ScheduledTask my-app; Start-ScheduledTask my-app` |
| A site in IIS | `& $env:SystemRoot\System32\inetsrv\appcmd.exe stop site my-app` | `& $env:SystemRoot\System32\inetsrv\appcmd.exe start site my-app` |

For the backup, let the monitoring expect a call every minute, wait for the message, and set it back to a day.

### In detail: the call of the backup

`backup.ps1` calls the address only after the new file is complete, with an ordinary `GET`. One call may take 15 seconds. When it fails, it tries again two times,
with 5 seconds between. It never prints the address, because whoever knows it can report a success. A monitoring that cannot be reached does not change the exit
code: `0` is a complete backup, `1` one that failed, and `2` means that it did not begin, because a folder or a value was wrong.

The address is a part of the task, and only administrators can see it there:

```text
(Get-ScheduledTask -TaskName my-app-backup).Actions.Arguments
```

## 3 Bring the backup back on another computer

This is the day on which the server is gone. Somebody who has not set it up should do it, with nothing but these pages. They need four things:
the files of the version, the passwords from the password manager, the certificate as a `.pfx` file, and the backup. For a site made of files, the
restore is a second installation: follow [Deploy to IIS](iis.md) on the other computer, and leave out the steps for the data.

**The copy must not work with real data.** Give it a database of its own, and passwords that do not send mail to customers.

1. Follow [Deploy on Windows](windows-service.md) or [Deploy to IIS](iis.md) on the other computer, up to the step that
   starts the application. This is step 8 for IIS, step 4 for a Windows service, and step 4 for a scheduled task.
2. Before that step, bring the data back. The file holds the folder `data`, so it goes into the folder above:

```powershell
$newest = Get-ChildItem '\\backup.example.com\my-app' -Filter 20*.zip | Sort-Object Name | Select-Object -Last 1
$newest | Format-List Name, Length
& "$env:SystemRoot\System32\tar.exe" -x -f $newest.FullName -C $app
Get-ChildItem "$app\data"
```

3. Go on until HTTPS works. The name still leads to the old server, so ask this computer directly:

```powershell
curl.exe -i --resolve app.example.com:443:127.0.0.1 https://app.example.com/health
```

To open it in a browser, write `127.0.0.1 app.example.com` into `C:\Windows\System32\drivers\etc\hosts` for that time, and take it out again.

**It worked when** you see your data in the application. Write down two numbers: how long it took, and how old the newest data was. They answer "how
long are we down, and what is lost, when the server is gone?" Then delete the copy, with its passwords.

## 4 Run the check

Back on the server. This command looks at the application and at the server, and changes nothing. `-Port` says where a service or a task listens.
Leave it out for a site in IIS:

```powershell
.\by-hand\windows\production-check.ps1 my-app https://app.example.com/health -Port 8080
```

This is a part of what it prints:

```text
my-app, a Windows service
  ok    It runs
  ok    It starts with the server
  FIX   Windows does not start it again after every crash
        Run: sc.exe failure my-app reset= 86400 actions= restart/5000/restart/5000/restart/5000
        Then: sc.exe failureflag my-app 1

What visitors see
  ok    https://app.example.com/health answers, with a certificate that is accepted

The backup
  LOOK  Nobody gets a message when my-app-backup does not run any more
        See: docs/by-hand/go-live-windows.md, step 2

1 to fix, 5 to look at. When one is that way on purpose, write the reason where the next person finds it.
```

- **`FIX`** is a gap. The line below says how to close it. Run the check again until there is none left.
- **`LOOK`** is something that a script cannot know, or that depends on your application. A person has to look.

In a script of your own, `$LASTEXITCODE` is `0` when there is nothing to fix, `1` when there is something, and `2` when it could not check.

### In detail: what it looks at

| Part | Questions |
|---|---|
| The application | Does it run, start with the server, and come back after a crash? Which account runs it, and is that one an administrator, or shared with others? |
| Its files | Can only administrators change the program? Can other users of the server read the program or the files with passwords? Has each version a folder of its own? |
| Its port | Does it listen only on `127.0.0.1`? For a site in IIS, there is no such port |
| What visitors see | Does the address answer over HTTPS, is the certificate good for more than 14 days, and does `http://` lead to `https://`? |
| The backup | Is there a task, did it end well the last time, and does it call a monitoring? |
| The server | Is the firewall on, is more than 20 % free on the disk of Windows and on each disk of the application, does the time service run? |

It never prints a password. When a name in the settings of a service looks like one, such as `DB_PASSWORD`, it prints the name.

## 5 Before the first users

The check cannot prove these. A line without a proof is not done:

| Done when | Proof |
|---|---|
| Only 80 and 443 are open to everybody | [`nmap`](https://nmap.org) is a program that tries the ports of a server. Run `nmap -Pn app.example.com` on a computer in another network. It has to name no other port as `open` |
| It comes back after a restart | `Restart-Computer`, then the address answers before anybody signs in |
| A message reaches a person | The failure on purpose in step 2 |
| Somebody knows when the certificate ends | A warning in the monitoring, tried with a limit of 1000 days |
| The backup can be restored | The two numbers of step 3, not older than three months |
| The backup survives an intruder | Try to delete a file of the backup from this server. The backup server keeps an older version, or refuses |
| A bad version does no harm | An update to a broken version, on a server for tests, goes back by itself |
| It holds the expected load | A load test on a server for tests |
| Somebody is responsible | The names, and what to do for each message, are where the person on call finds them |

## 6 Every month

**Restart, with the updates.** Windows needs it about once a month. Take the server for tests first, and plan an hour. The address has to answer
again before anybody signs in:

```powershell
Restart-Computer
```

Then run the check of [step 4](#4-run-the-check). It also says how much is free on each disk that the application uses, and when the certificate ends.

**Delete old versions**, and keep the last three: the check names the one that runs. This shows all of them, and deletes `0.9.0`:

```powershell
Get-ChildItem "$app\releases" -Directory | Sort-Object LastWriteTime | Select-Object Name, LastWriteTime
Remove-Item "$app\releases\0.9.0" -Recurse
```

**Look at your own parts.** Is there a security update for the runtime, such as .NET or Node.js, or for a package that your application uses? No
update of Windows brings these for all of them.

**Every three months**, do [step 3](#3-bring-the-backup-back-on-another-computer) again, and let another person do it.

## When this is not enough

One server means a gap of some seconds at every update, and an hour or more when the server is lost.

- **It may never be down:** two servers, and in front of them a load balancer, which sends each visitor to one that works. [Several servers](../production/several-servers.md).
- **A pipeline should install new versions:** [Update from a pipeline](../production/windows.md#10-update-from-a-pipeline). Its script works only
  with a `service.conf`, and not with what these pages have set up. You would install the application again in
  [that way](../deploy/windows-service.md). The data stays where it is.
- **Proxies, own certificates, no internet:** [In a company](../production/company.md).

**What was tested:** a test runs the commands of this page, apart from those in the parts "In detail", on Windows Server 2025, with a site in IIS, and `production-check.ps1` also with a service
and a scheduled task. It does not cover `sconfig`, a restart, a second computer, a domain, and a real monitoring: a small server of the test
takes the call of the backup.
