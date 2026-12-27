# Windows service

Any program runs on a Windows server without anybody signed in: it starts with the server, comes back after a crash, writes its output to a
log, and an update that fails is taken back. About 15 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/windows-service.md).

**You need** Windows Server or Windows 10 or 11, and administrator rights. The example is called `my-app` and listens on port 8080. A web
application in ASP.NET Core can also run [in IIS](iis.md).

You do not have to write your program as a Windows service. The toolkit starts it with a scheduled task and looks after it.
[How it works](../windows.md#how-it-works)

![An ordinary program becomes a scheduled task, a program written as a Windows service becomes a service, a web application becomes a site in IIS](../diagrams/windows-types.png)

## 1 Get the toolkit

Open PowerShell with "Run as administrator":

```powershell
git clone https://github.com/NemesLaszlo/production-toolkit.git 'C:\Program Files\ToolkitScripts'
cd 'C:\Program Files\ToolkitScripts'
```

Without Git, download the ZIP file from GitHub and unpack it there. All commands below are run from this folder. When Windows refuses to run
the scripts:

```powershell
Get-ChildItem -Recurse -Include *.ps1 | Unblock-File
Set-ExecutionPolicy RemoteSigned -Scope LocalMachine
```

## 2 Copy your program to the server

Each version gets a folder of its own below `releases`. Windows cannot overwrite a program that runs, and the way back needs the old files.

| Your application | Build it with | The server needs |
|---|---|---|
| .NET, with everything included | `dotnet publish -c Release -r win-x64 --self-contained -o publish` | Nothing |
| .NET | `dotnet publish -c Release -o publish` | The .NET runtime |
| Node.js | `npm ci --omit=dev`, and your files | Node.js |
| Java | `mvn package`, and take the `.jar` | A Java runtime |
| Python | Your files | Python, installed **for all users** |

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.0.0' -Recurse      # the files that you have copied to the server
```

## 3 Create the settings

Name what starts the program: an `.exe`, or a `.dll`, `.jar`, `.js` or `.py`, which the toolkit knows how to start.

```powershell
.\toolkit.ps1 new my-app -Program releases\1.0.0\MyApp.exe -Port 8080 -Health /health -Data data
```

- `-Health` is an address that answers without a sign-in when the application works. Without it, `/` is used. `-Port none` is for a program
  that listens on no port.
- `-Data` is the only folder that the program can write to. Leave it out when it writes no files.
- Only `.\toolkit.ps1 new my-app` asks for everything instead.

The result is `C:\Program Files\my-app\service.conf`. These are its lines without the comments:

```ini
NAME=my-app
DESCRIPTION=my-app
TYPE=program
WORKING_FOLDER=./releases/1.0.0
COMMAND=./releases/1.0.0/MyApp.exe
ENV=PORT=8080
WRITABLE_PATH=./data
ENV_FILE=./my-app.env
HEALTH_URL=http://127.0.0.1:8080/health
HEALTH_TIMEOUT=60
STOP_TIMEOUT=30
```

An ASP.NET Core program as an `.exe` does not read `PORT`. Change that line to `ENV=ASPNETCORE_URLS=http://127.0.0.1:8080`. For a `.dll`, `new`
writes it this way by itself. [All keys](../configuration.md)

**Passwords** go into `my-app.env`, one `NAME=value` in each line. Only administrators and the account of the service can read it.

## 4 Check, then install

```powershell
.\toolkit.ps1 check my-app
.\toolkit.ps1 install my-app
```

`check` changes nothing. When something is wrong, it says what, and how to repair it. `install` starts the program and waits until
`HEALTH_URL` answers. When nothing answers, it removes the service again and shows the last lines of the log.

**It worked when** `curl.exe http://127.0.0.1:8080/health` on the server answers, also after a restart of the server and before anybody signs in.

## 5 Update, and go back

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse
.\toolkit.ps1 update my-app 1.1.0
```

When 1.1.0 does not answer, 1.0.0 runs again, and `service.conf` names it again. To go back later: `.\toolkit.ps1 update my-app 1.0.0`. The data
does not go back with it: [What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

## 6 Make it ready for production

```powershell
.\toolkit.ps1 audit my-app
```

It prints what is fine, what to fix and how, and what only a person can tell. What is always left to do:

| Step | Guide |
|---|---|
| HTTPS with IIS in front. Until then, only the server itself reaches the application | [HTTPS with IIS](../production/windows.md#7-https-with-iis) |
| An account of its own, for file shares and SQL Server | [Accounts](../windows.md#accounts) |
| Updates, firewall and access to the server | [A safe server](../production/windows.md#2-a-safe-server) |
| A backup in another place, restored once | [Backup and restore](../production/windows.md#8-backup-and-restore) |
| A message when it is down | [Monitoring](../production/windows.md#9-monitoring) |

## When it does not start

`.\toolkit.ps1 logs my-app` shows what the program wrote. The usual reasons:

| You see | Do this |
|---|---|
| `Other users can change what this service runs` | The folder is directly below `C:\`. Use `C:\Program Files\my-app`, or run the command that the message shows |
| "COMMAND was not found in the PATH of the machine" | The runtime was installed for your user only. Install it for all users |
| "Access is denied" in the log | The program writes somewhere else. Add the folder: `WRITABLE_PATH=./logs` |
| `did not answer within 60 seconds` | Is the port right? Does the address answer without a sign-in? A slow start needs `HEALTH_TIMEOUT=180` |
| `cannot read ...\my-app.env` | The service has another `ACCOUNT` now. Run the `icacls` command that the message shows |
| `did not come to its end` | The first installation was cut off. `.\toolkit.ps1 uninstall my-app`, then install again. Your files and data stay |
| Works by hand, but not as a service | It runs as `LOCAL SERVICE`, without your drives, variables and rights: [Accounts](../windows.md#accounts) |

More: [Troubleshooting](../troubleshooting.md).

## A program that was written as a Windows service

With `AddWindowsService()` in .NET, for example, it should appear in the Services console. Add `NATIVE_SERVICE=yes` to `service.conf`, remove
`WORKING_FOLDER` and `ENV_FILE`, and install. [What is different then](../windows.md#native-services)
