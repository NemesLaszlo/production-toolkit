# Linux service

Your program runs as a systemd service. It starts with the server, comes back after a crash, has an account of its own, and an
update that fails is taken back. About 15 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/linux.md).

**You need** a server with systemd (Ubuntu, Debian, Rocky, AlmaLinux, RHEL) and `sudo`. The example is called `my-app` and
listens on port 8080: use your own name and port.

![install.sh reads service.conf once and writes the systemd files. systemd starts the program with its own account. The program writes only to its data folder](../diagrams/linux.png)

## 1 Get the toolkit

On the server:

```bash
sudo git clone https://github.com/NemesLaszlo/production-toolkit.git /opt/production-toolkit
cd /opt/production-toolkit
```

All commands below are run from this folder. For production, take [a fixed commit](../production/linux.md#3-the-toolkit).

## 2 Copy your program to the server

Each version gets a folder of its own below `releases`. That is what makes the way back possible.

| Your application | Build it with | The server needs |
|---|---|---|
| .NET | `dotnet publish -c Release -o publish` | The ASP.NET Core runtime |
| .NET, with everything included | `dotnet publish -c Release -r linux-x64 --self-contained -o publish` | Nothing |
| Node.js | `npm ci --omit=dev`, and your files | `node` in `/usr/bin` |
| Java | `mvn package`, and take the `.jar` | A Java runtime |
| Go, Rust | The program itself | Nothing |
| Python | Your files, and [an environment](#python) | `python3` |

```bash
sudo mkdir -p /opt/my-app/releases/1.0.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.0.0/       # the files that you have copied to the server
```

## 3 Create the settings

Name what starts the program. The toolkit knows how to start a `.dll`, `.jar`, `.js` and `.py`:

```bash
sudo ./toolkit.sh new my-app --program releases/1.0.0/MyApp.dll --port 8080 --health /health --data data
```

- `--health` is an address that answers without a sign-in when the application works. Without it, `/` is used.
- `--data` is the only folder that the program can write to. Leave it out when it writes no files.
- Only `sudo ./toolkit.sh new my-app` asks for everything instead.

The result is `/opt/my-app/service.conf`. These are its lines without the comments:

```ini
NAME=my-app
DESCRIPTION=my-app
TYPE=program
WORKING_FOLDER=./releases/1.0.0
COMMAND=dotnet
ARGUMENT=MyApp.dll
ENV=ASPNETCORE_URLS=http://127.0.0.1:8080
WRITABLE_PATH=./data
ENV_FILE=./my-app.env
HEALTH_URL=http://127.0.0.1:8080/health
HEALTH_TIMEOUT=60
STOP_TIMEOUT=30
```

`./` is the folder of `service.conf`. Settings go into more `ENV` lines. [All keys](../configuration.md)

**Passwords** go into `/opt/my-app/my-app.env`, which only root can read, one `NAME=value` in each line. Do not put settings
into the folder of the version: the next one does not have them.

```bash
sudo nano /opt/my-app/my-app.env          # for example  ConnectionStrings__Default=Server=db;Password=...
```

## 4 Check, then install

```bash
sudo ./toolkit.sh check my-app
```

```text
All checks passed for my-app (program).
```

When something is wrong, it says what and how to repair it. Nothing has changed yet. Then:

```bash
sudo ./toolkit.sh install my-app
```

```text
All checks passed for my-app (program).
Creating the system account my-app
Writing /etc/systemd/system/my-app.service

my-app is running and starts with the system.
  Status:      systemctl status my-app
  Restart:     sudo systemctl restart my-app
  Log:         journalctl -u my-app -f
  What is missing for production: sudo /opt/production-toolkit/toolkit.sh audit my-app
```

**It worked when** `curl http://127.0.0.1:8080/health` on the server answers.

## 5 Update, and go back

Copy the new version into a folder of its own, and name it:

```bash
sudo mkdir -p /opt/my-app/releases/1.1.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.1.0/
sudo ./toolkit.sh update my-app 1.1.0
```

When 1.1.0 does not answer, 1.0.0 runs again, and `service.conf` names it again. To go back later, run
`sudo ./toolkit.sh update my-app 1.0.0`. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do).

A version can look like `1.4.0`, `v1.4.0`, `1355` or `2026.12.1-rc.1`.

## 6 Make it ready for production

```bash
sudo ./toolkit.sh audit my-app
```

It prints what is fine, what to fix and how, and what only a person can tell. What is always left to do:

| Step | Guide |
|---|---|
| HTTPS with nginx or Apache. Until then, only the server itself reaches the application | [Reverse proxy](../reverse-proxy.md) |
| Updates of the system, SSH, firewall | [A safe server](../production/linux.md#2-a-safe-server) |
| A backup in another place, restored once | [Backup and restore](../production/linux.md#8-backup-and-restore) |
| A message when it is down | [Monitoring](../production/linux.md#9-monitoring) |
| Updates from a pipeline | [Update from a pipeline](../production/linux.md#10-update-from-a-pipeline) |

## When it does not start

`install` shows the last lines of the log. The usual reasons:

| You see | Do this |
|---|---|
| `COMMAND dotnet was not found in the system folders` | Install the runtime for the whole system, not only for your user. nvm and SDKMAN install into a home folder, which a service does not see |
| `Other users can change what this service runs` | `sudo chown -R root:root /opt/my-app/releases && sudo chmod -R go-w /opt/my-app/releases` |
| "Read-only file system" or "Permission denied" in the log | The program writes somewhere else. Add the folder: `WRITABLE_PATH=./logs`. Better, let it write its log to the console |
| `did not answer within 60 seconds` | Is the port right? Does the address answer without a sign-in? A slow start needs `HEALTH_TIMEOUT=180` |
| Works by hand, but not as a service | It runs as the account `my-app`, without your variables and your home folder. Put what it needs into `ENV` |

More: [Troubleshooting](../troubleshooting.md). What the installer sets up: [Linux](../linux.md).

## Python

Create the environment on the server, in the folder of the version. It cannot be copied from another path:

```bash
cd /opt/my-app/releases/1.0.0
sudo python3 -m venv .venv
sudo .venv/bin/pip install -r requirements.txt
```

Then start the server of your framework from it: `--program releases/1.0.0/.venv/bin/gunicorn`, and add its arguments to
`service.conf`, one in each line. `COMMAND` changes with every version, and `WORKING_FOLDER` too:

```ini
WORKING_FOLDER=./releases/1.0.0
COMMAND=./releases/1.0.0/.venv/bin/gunicorn
ARGUMENT=--bind=127.0.0.1:8080
ARGUMENT=myapp:app
```
