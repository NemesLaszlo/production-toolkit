# Windows service

Any program runs on a Windows server without anybody signed in: it starts with the server, comes back after a crash, writes its output to a
log, and an update that fails is taken back. About 15 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/windows-service.md).

**You need** Windows Server or Windows 10 or 11, and administrator rights. The example is called `my-app` and listens on port 8080. A web
application in ASP.NET Core can also run [in IIS](iis.md).

You do not have to write your program as a Windows service. The toolkit starts it with a scheduled task and looks after it.
[How it works](../windows.md#how-it-works)

![An ordinary program becomes a scheduled task, a program written as a Windows service becomes a service, a web application becomes a site in IIS](../diagrams/windows-types.png)

Is your application ready for a server? [Prepare your application](../prepare-app.md) shows what it needs, such as the address `/health` that the
commands below use.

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

Does the server have a second disk? Then read [On a second disk](#on-a-second-disk) first.

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.0.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.0.0' -Recurse -Force      # the files that you have copied to the server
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
ENV=DATA_FOLDER=C:\Program Files\my-app\data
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

The first installation also **closes the folder `my-app`**. Until then, every user of the server and every other program can read what is below
`C:\Program Files`. Afterwards, only administrators and the account of the service can. Administrators own the files, so the program cannot
change itself, and neither can somebody who breaks into it.

The installer creates this account, with the name of the service and a password that nobody sees. **No other application uses it**, so none can read the
files and passwords of this one. `uninstall` removes it again. For a file share or SQL Server with Windows Authentication, name another account:
[Accounts](../windows.md#accounts).

**It worked when** `curl.exe http://127.0.0.1:8080/health` on the server answers, also after a restart of the server and before anybody signs in.

## 5 Update, and go back

```powershell
$null = New-Item -ItemType Directory 'C:\Program Files\my-app\releases\1.1.0' -Force
Copy-Item .\publish\* 'C:\Program Files\my-app\releases\1.1.0' -Recurse -Force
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

## On a second disk

Data grows, and a full disk of Windows stops the whole server. When there is a second disk, such as `D:`, put your applications there. First create a
folder for all of them, once for each server. A new disk lets every user create and change files, so close this folder for everybody except
administrators and the system. The two numbers in the command stand for them in every language of Windows. The second line makes the administrators the
owner, because somebody could have created this folder before, and an owner can give the rights back:

```powershell
$null = New-Item -ItemType Directory D:\Apps -Force
icacls.exe D:\Apps /setowner '*S-1-5-32-544'
icacls.exe D:\Apps /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
```

Then copy your files in step 2 to `D:\Apps\my-app\releases\1.0.0`, and name the folder in step 3:

```powershell
.\toolkit.ps1 new my-app -Folder D:\Apps\my-app -Program releases\1.0.0\MyApp.exe -Port 8080 -Health /health -Data data
```

Until it is installed, the toolkit looks for the name only below `C:\Program Files`. So give the folder in the place of the name:

```powershell
.\toolkit.ps1 check D:\Apps\my-app
.\toolkit.ps1 install D:\Apps\my-app
```

From then on, `my-app` is enough for all commands, also for an update. The log of the program stays in `C:\Program Files\production-toolkit`, 60 MB
at most.

## When it does not start

`.\toolkit.ps1 logs my-app` shows what the program wrote. The usual reasons:

| You see | Do this |
|---|---|
| `Other users can change what this service runs` | The folder is directly below `C:\`, or on a second disk that is still open. Use `C:\Program Files\my-app`, or run the command that the message shows |
| "COMMAND was not found in the PATH of the machine" | The runtime was installed for your user only. Install it for all users |
| "Access is denied" in the log | The program writes somewhere else. Add the folder: `WRITABLE_PATH=./logs` |
| `did not answer within 60 seconds` | Is the port right? Does the address answer without a sign-in? A slow start needs `HEALTH_TIMEOUT=180` |
| Another program cannot read files in the folder any more | The first installation has closed it. Move what others need into a folder of its own |
| `cannot read ...\my-app.env` | The service has another `ACCOUNT` now. Run the `icacls` command that the message shows |
| `did not come to its end` | The first installation was cut off. `.\toolkit.ps1 uninstall my-app`, then install again. Your files and data stay |
| Works by hand, but not as a service | It runs with an account of its own, without your drives, variables and rights: [Accounts](../windows.md#accounts) |

More: [Troubleshooting](../troubleshooting.md).

## A program that was written as a Windows service

With `AddWindowsService()` in .NET, for example, it should appear in the Services console. Add `NATIVE_SERVICE=yes` to `service.conf`, remove
`WORKING_FOLDER` and `ENV_FILE`, and install. [What is different then](../windows.md#native-services)
