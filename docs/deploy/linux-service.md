# Linux service

Your program runs as a systemd service. It starts with the server, comes back after a crash, has an account of its own, and an
update that fails is taken back. About 15 minutes.

This is the way with one command and one file, `service.conf`. To do and see each step yourself: [step by step](../by-hand/linux.md).

systemd is the part of Linux that starts programs together with the server, and starts them again after a crash. A service is a program that it looks
after.

**You need** an application that is [prepared for a server](../prepare-app.md), and a server with systemd (Ubuntu, Debian, Rocky, AlmaLinux, RHEL),
`sudo`, `git` and `curl`. The example is called `my-app` and listens on port 8080: use your own name and port.

![install.sh reads service.conf once and writes the systemd files. systemd starts the program with its own account. The program writes only to its data folder](../diagrams/linux.png)

## 1 Get the toolkit

On the server:

```bash
sudo git clone https://github.com/NemesLaszlo/production-toolkit.git /opt/production-toolkit
cd /opt/production-toolkit
```

All commands below are run from this folder. For production, use [a fixed commit](../production/linux.md#3-the-toolkit), so that every server has the
same scripts, and they change only when you want it.

## 2 Copy your program to the server

Each version gets a folder of its own below `releases`. That is what makes the way back possible.

| Your application | Build it with | The server needs |
|---|---|---|
| .NET | `dotnet publish -c Release -o publish` | The ASP.NET Core runtime |
| .NET, with everything included | `dotnet publish -c Release -r linux-x64 --self-contained -o publish` | Nothing |
| Node.js | `npm ci --omit=dev`, then copy your files together with `node_modules`. Run it on Linux: some packages contain parts that fit only to one system | `node` in `/usr/bin` |
| Java | `mvn package`, and take the `.jar` | A Java runtime |
| Go, Rust | The program itself | Nothing |
| Python | Your files, and [an environment](#python) | `python3` |

On your computer, copy the result to the server. The first line removes the files of the version before:

```text
ssh you@SERVER rm -rf /tmp/publish
scp -r publish you@SERVER:/tmp/publish
```

Then, on the server:

```bash
sudo mkdir -p /opt/my-app/releases/1.0.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.0.0/
```

![On your computer, a build makes the folder publish out of your code, with only what the server needs. scp copies it over SSH to /tmp/publish on the server, and sudo cp copies it from there into /opt/my-app/releases/1.1.0, which belongs to root. The version before, 1.0.0, has a folder of its own and still runs](../diagrams/files-to-server.png)

The picture shows the second version, 1.1.0, as in step 5. The first one, 1.0.0, takes the same way.

## 3 Create the settings

Name what starts the program. The toolkit knows how to start a `.dll`, `.jar`, `.js` and `.py`:

```bash
sudo ./toolkit.sh new my-app --program releases/1.0.0/MyApp.dll --port 8080 --health /health --data data
```

- `--health` is the [health check](../prepare-app.md#1-an-address-that-says-whether-it-works), an address that answers without a sign-in when the
  application works. Without it, `/` is used.
- `--data` is the [only folder that the program can write to](../prepare-app.md#5-data-goes-into-one-folder), here `/opt/my-app/data`. Leave it out
  when it writes no files.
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

**Your application has to know its data folder.** It starts in the folder of its version, where it cannot write. When it reads the place from
`DATA_FOLDER`, as in [the examples](../prepare-app.md#a-complete-example), it needs this line, with the whole path: `ENV=DATA_FOLDER=/opt/my-app/data`.
`new --data` writes it for you. Your code reads another name? Then change the name in this line.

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
Closing /opt/my-app: only root and the account my-app can open it now
Writing /etc/systemd/system/my-app.service

my-app is running and starts with the system.
  Status:      systemctl status my-app
  Restart:     sudo systemctl restart my-app
  Log:         journalctl -u my-app -f
  What is missing for production: sudo /opt/production-toolkit/toolkit.sh audit my-app
```

**It worked when** `curl http://127.0.0.1:8080/health` on the server answers.

**Who can read what.** Every application gets an account of its own, here `my-app`, and its folder is closed for everybody else: other users
of the server, and other applications, cannot read its program and the files next to it. So look into it with `sudo`. The files belong to
root, and the program can only read them. That is on purpose: the owner of a file can always change it, and somebody who breaks into the
application could then replace the program. It can write only to its data folder.

**The settings are not secret.** `install` writes the values of `ENV`, `ARGUMENT` and `COMMAND` into `/etc/systemd/system/my-app.service`, and every
user of the server can read this file. So passwords belong into `my-app.env`, the file in `ENV_FILE`. systemd reads it as root, and hands the values
to the program.

The installer closes the folder at the **first** installation. It leaves a service that was installed before as it is, and `audit` then prints
the command. In some cases it leaves the folder open also at the first installation, and prints a `NOTE` with the reason:
[Where to put the application](../linux.md#where-to-put-the-application).

**In detail:** `sudo ./toolkit.sh show my-app` prints the unit, the file that systemd gets. [Linux](../linux.md#what-the-installer-sets-up) explains
when the service is started again, how it is stopped, and which exit codes there are. [Hardening](../hardening.md#programs-on-linux) has every line of
its sandbox.

## 5 Update, and go back

Copy the new version into a folder of its own, and name it:

```bash
sudo mkdir -p /opt/my-app/releases/1.1.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.1.0/
sudo ./toolkit.sh update my-app 1.1.0
```

`update` writes the new number into `service.conf`, wherever a path contains `releases/1.0.0`, and installs. When 1.1.0 does not answer, 1.0.0 runs
again, and `service.conf` names it again. To go back later, run `sudo ./toolkit.sh update my-app 1.0.0`. The data does not go back with it: [What a
rollback cannot do](../operations.md#what-a-rollback-cannot-do).

A version can look like `1.4.0`, `v1.4.0`, `1355` or `2026.12.1-rc.1`.

## 6 Make it ready for production

```bash
sudo ./toolkit.sh audit my-app
```

It prints what is fine, what to fix and how, and what only a person can tell. What is always left to do:

| Step | Guide |
|---|---|
| HTTPS. Until then, only the server itself reaches the application | [HTTPS with nginx](../by-hand/https.md), or [with Apache](../by-hand/https-apache.md) when it already runs on this server. Then come back to this list |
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
| "Read-only file system" or "Permission denied" in the log | The program writes somewhere else. Does it know its data folder, as in step 3? For another folder: `WRITABLE_PATH=./logs`. Better, let it [write its log to the screen](../prepare-app.md#4-messages-go-to-the-screen) |
| `did not answer within 60 seconds` | Is the port right, and does the program [listen on it](../prepare-app.md#3-it-listens-where-you-tell-it-to)? Does the address answer without a sign-in? A slow start needs `HEALTH_TIMEOUT=180` |
| Works by hand, but not as a service | It runs as the account `my-app`, without your variables and your home folder. Put what it needs into `ENV` |

More: [Troubleshooting](../troubleshooting.md). What the installer sets up: [Linux](../linux.md).

## Python

Create the environment on the server, in the folder of the version. It cannot be copied from another path, so every new version needs these two lines
again, with its own number:

```bash
sudo python3 -m venv /opt/my-app/releases/1.0.0/.venv          # Debian and Ubuntu: sudo apt-get install -y python3-venv first
sudo /opt/my-app/releases/1.0.0/.venv/bin/pip install -r /opt/my-app/releases/1.0.0/requirements.txt
```

The server that runs your framework has to be in `requirements.txt`, for example gunicorn. In step 3, name it as the program:
`--program releases/1.0.0/.venv/bin/gunicorn`. Then open `/opt/my-app/service.conf` and change two things. `WORKING_FOLDER` has to be the folder with your code,
because `new` has written the folder of gunicorn there. And gunicorn needs its arguments, one in each line:

```ini
WORKING_FOLDER=./releases/1.0.0
COMMAND=./releases/1.0.0/.venv/bin/gunicorn
ARGUMENT=--bind=127.0.0.1:8080
ARGUMENT=myapp:app
```

`myapp:app` is the object `app` in the file `myapp.py`. For FastAPI, take uvicorn in the place of gunicorn, with these arguments:

```ini
ARGUMENT=main:app
ARGUMENT=--host=127.0.0.1
ARGUMENT=--port=8080
ARGUMENT=--timeout-graceful-shutdown=8
```

At an update, `toolkit.sh update` writes the new version into both paths.
