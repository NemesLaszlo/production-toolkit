# Deploy on Linux

Your program runs as a systemd service, step by step. systemd is the part of Linux that starts programs together with the server, and starts them
again after a crash. A service is a program that it looks after, and a unit is the file that describes this service. For each step there is a ready
file or a small script in the folder [`by-hand/linux`](../../by-hand/linux): you copy it, change a few lines, and see what happens. About 30 minutes.
Then come [HTTPS](https.md) and [Go live on Linux](go-live-linux.md), and your application is ready for its users.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Linux service with one command](../deploy/linux-service.md).

**You need**

- an application that is [prepared for a server](../prepare-app.md),
- a server with systemd (Ubuntu, Debian, Rocky, AlmaLinux, RHEL), and an account on it that may use `sudo`,
- `git` and `curl` on the server: `sudo apt-get install -y git curl`, or with `dnf` on Rocky, AlmaLinux and RHEL,
- the runtime of your language on the server, installed for the whole system: the ASP.NET Core runtime, Node.js, Java or Python. Go, Rust and .NET
  programs with everything included need none.

The example is a .NET application called `my-app` on port 8080.

![systemd reads my-app.service and the passwords, and starts the version to which the link current leads, as the user my-app. This user can read the program but not change it, and writes only to /var/lib/my-app. Other users can open neither of them. A backup takes this folder to another place every night](../diagrams/by-hand-linux.png)

## Before step 1: build it, and copy it to the server

Build your program on your computer, and copy the result to the server. `scp` copies files over SSH. The files wait in `/tmp/publish`, until step 2
gives them their place. This is the example for .NET. [What to build for other
languages](../deploy/linux-service.md#2-copy-your-program-to-the-server)

```text
dotnet publish -c Release -o publish
ssh you@SERVER rm -rf /tmp/publish          # the files of the version before
scp -r publish you@SERVER:/tmp/publish
```

![On your computer, a build makes the folder publish out of your code, with only what the server needs. scp copies it over SSH to /tmp/publish on the server, and sudo cp copies it from there into /opt/my-app/releases/1.1.0, which belongs to root. The version before, 1.0.0, has a folder of its own and still runs](../diagrams/files-to-server.png)

The picture shows the second version, 1.1.0, as in step 6. The first one, 1.0.0, takes the same way.

## 1 Get the toolkit

```bash
sudo git clone https://github.com/NemesLaszlo/production-toolkit.git /opt/production-toolkit
```

| File in `by-hand/linux` | What it does | Step |
|---|---|---|
| [`my-app.service`](../../by-hand/linux/my-app.service) | Tells systemd how to run your program, with few rights | 4 |
| [`update.sh`](../../by-hand/linux/update.sh) | Starts another version, and goes back when it does not answer | 6 |
| [`my-app-backup.service`](../../by-hand/linux/my-app-backup.service), [`.timer`](../../by-hand/linux/my-app-backup.timer) | An encrypted backup every night | 7 |
| [`production-check.sh`](../../by-hand/linux/production-check.sh) | Shows what is still missing for production | 8 |

Your application has another name, such as `shop`? Write it in the place of `my-app` in every command. The name is also inside of the files, so do not
copy them with `install` as below, but with `sed`, which replaces it on the way. In step 4, for example:

```text
sed 's/my-app/shop/g' /opt/production-toolkit/by-hand/linux/my-app.service | sudo tee /etc/systemd/system/shop.service
```

A name has up to 31 lower-case letters, digits and hyphens, and starts with a letter.

## 2 Create the account and the folders

The program gets an account that nobody can sign in with. **Give every application one of its own**, also when ten of them run on the
same server: whoever breaks into one of them then cannot read the program, the data and the passwords of the others. Each version gets a
folder of its own, and the link `current` leads to the one that runs:

```bash
sudo useradd --system --user-group --no-create-home --home-dir /var/lib/my-app --shell /usr/sbin/nologin my-app
sudo install -d -m 750 -o root -g my-app /opt/my-app              # only root and my-app can open this folder
sudo install -d -m 755 /opt/my-app/releases /opt/my-app/releases/1.0.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.0.0/
sudo chown -R root:root /opt/my-app/releases/1.0.0
sudo chmod -R u=rwX,go=rX /opt/my-app/releases/1.0.0
sudo ln -sfn releases/1.0.0 /opt/my-app/current
```

![Two applications on one server, each with a user of its own. A user reads its program, writes its data, and cannot open the files of the other application. When somebody breaks into one, its data and passwords are in danger, and the other application stays safe](../diagrams/own-user.png)

This is who can do what afterwards. Step 3 creates the passwords, and step 4 the folder for the data:

| | Belongs to | The program, as `my-app` | Other users, and other applications |
|---|---|---|---|
| The program, `/opt/my-app/releases` | root | Can read it, and not change it | Cannot open it |
| The passwords, `/opt/my-app/my-app.env` | root | Cannot open the file. systemd reads it as root, and hands over the values | Cannot open it |
| The data, `/var/lib/my-app` | `my-app` | Can read and change it | Cannot open it |

**Why does the program belong to root, and not to `my-app`?** The owner of a file can always change it, also when it is marked as read-only, because
the owner can take that mark away. Somebody who finds a hole in your application can do everything that `my-app` can do. If the program belonged to
`my-app`, this person could put another one in its place, and that one would still run after every restart. A program only needs to read its own
files, so it loses nothing. You change them with `sudo`, at an update.

**Why do the files inside look open?** `ls -l` shows that everybody may read them. But nobody gets there without going through
`/opt/my-app`, and that folder is closed for everybody except root and `my-app`. A new version is behind the same door, without
another command.

## 3 Write the passwords

They get a file that only root can read. systemd hands them to the program as variables:

```bash
sudo touch /opt/my-app/my-app.env
sudo chmod 600 /opt/my-app/my-app.env
sudoedit /opt/my-app/my-app.env          # one NAME=value in each line, without spaces around the =
```

Write what your application reads, for example `DATABASE_URL=...`. It has no passwords? Create the file anyway, and leave it empty: without it, the
service does not start.

## 4 Copy the service, and change it

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/linux/my-app.service /etc/systemd/system/
sudoedit /etc/systemd/system/my-app.service
```

This file is the systemd unit. It says what to start, as which user, with which settings, and what the program may do. Two places depend on your
application. They are marked with `CHANGE`:

| Your application | `ExecStart=` | `Environment=` |
|---|---|---|
| .NET | `/usr/bin/dotnet MyApp.dll` | `ASPNETCORE_URLS=http://127.0.0.1:8080` |
| .NET with everything included, Go, Rust | `/opt/my-app/current/my-app` | The same, or what your program reads |
| Node.js | `/usr/bin/node server.js` | `HOST=127.0.0.1` and `PORT=8080`, when your code reads them |
| Java with Spring Boot | `/usr/bin/java -jar my-app.jar` | `SERVER_ADDRESS=127.0.0.1` and `SERVER_PORT=8080` |
| Python with Flask or Django | `/opt/my-app/current/.venv/bin/gunicorn --bind=127.0.0.1:8080 myapp:app` | |
| Python with FastAPI | `/opt/my-app/current/.venv/bin/uvicorn main:app --host 127.0.0.1 --port 8080 --timeout-graceful-shutdown 8` | |

Each variable needs a line of its own, for example `Environment=HOST=127.0.0.1` and below it `Environment=PORT=8080`. Keep the line
`Environment=DATA_FOLDER=/var/lib/my-app`, and let your code [read this variable](../prepare-app.md#5-data-goes-into-one-folder): it is the only folder
that the program can write to. Do not write passwords here. Every user of the server can read this file.

**Python:** create the environment on the server, in the folder of its version, and install your packages into it. gunicorn or uvicorn has to be in
`requirements.txt`. The environment cannot be copied from another path, so do this again for every new version, before you change over in step 6:

```text
sudo python3 -m venv /opt/my-app/releases/1.0.0/.venv          # Debian and Ubuntu: sudo apt-get install -y python3-venv first
sudo /opt/my-app/releases/1.0.0/.venv/bin/pip install -r /opt/my-app/releases/1.0.0/requirements.txt
```

The rest can stay: it comes back after a crash, has 30 seconds to [finish its work](../prepare-app.md#6-it-stops-when-it-is-told-to), can write only to
`/var/lib/my-app`, and everything else is closed.

### In detail: the unit

| In the file | What systemd does |
|---|---|
| `WorkingDirectory=/opt/my-app/current` | Goes through the link at every start. That is why an update only has to change the link and restart the service |
| `EnvironmentFile=` | Reads the passwords as root, and gives them to the program as variables. The program itself cannot open the file |
| `Restart=always`, `RestartSec=5` | Starts the program again five seconds after it has ended, whatever its exit code was |
| `StartLimitIntervalSec=0` | Tries again for as long as it takes. Without this line, systemd gives up after five quick failures |
| `TimeoutStopSec=30` | Sends the signal `SIGTERM` at a stop. A program that still runs after 30 seconds is ended with `SIGKILL` |
| `SuccessExitStatus=143` | 143 is 128 + 15, the number of `SIGTERM`. .NET and Java end like this after an ordinary stop, so it is no error |
| `RestartPreventExitStatus=78` | 78 means that a setting is wrong or missing. systemd then does not start the program again, so the message is the last line of the log. [How your program ends like this](../prepare-app.md#a-complete-example) |
| `StateDirectory=my-app`, `StateDirectoryMode=0750` | Creates `/var/lib/my-app` for the account at the start. Other users cannot open it |
| `ProtectSystem=strict` and all lines below it | The sandbox: a list of rights that the program does not get. [Each line, why it is there, and what to do when it is in the way](../hardening.md#programs-on-linux) |

Your program ends with the exit code 78 when a setting is wrong? Then trying again does not help. Add `RestartPreventExitStatus=78` below `RestartSec=5`,
and systemd leaves it stopped.

```text
systemctl cat my-app                              # the file that systemd uses
systemctl show my-app -p User,NRestarts,ExecMainStatus     # the account, how often it was started again, the last exit code
systemd-analyze security my-app                   # each right, and at the end a number: 0 for none, 10 for all
```

## 5 Start it

```bash
sudo systemd-analyze verify /etc/systemd/system/my-app.service      # prints nothing about my-app when the file is fine
sudo systemctl daemon-reload
sudo systemctl enable --now my-app                                  # now, and after every start of the server
```

**It worked when** the first command says `active (running)`, and the second one answers. `/health` is the [health
check](../prepare-app.md#1-an-address-that-says-whether-it-works) of your application. It has none? Then take an address that answers without a
sign-in and without an error, such as `/`. The update in step 6 asks the same one.

```bash
systemctl status my-app --no-pager
curl --silent --fail --retry 30 --retry-delay 1 --retry-all-errors http://127.0.0.1:8080/health && echo "It answers."
sudo ss -ltn "sport = :8080"                      # 127.0.0.1:8080. With 0.0.0.0 or *, everybody can reach it
```

Its log: `sudo journalctl -u my-app -f`. After a change of `my-app.env`: `sudo systemctl restart my-app`. After a change of the
service file: `sudo systemctl daemon-reload` before it.

## 6 Update, and go back

Build the new version, and copy it to `/tmp/publish` with the same three commands as [before step
1](#before-step-1-build-it-and-copy-it-to-the-server). Then give it a folder of its own while the old one still runs:

```bash
sudo mkdir -p /opt/my-app/releases/1.1.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.1.0/
sudo chown -R root:root /opt/my-app/releases/1.1.0
sudo chmod -R u=rwX,go=rX /opt/my-app/releases/1.1.0
```

Then change over:

```bash
sudo /opt/production-toolkit/by-hand/linux/update.sh my-app 1.1.0 http://127.0.0.1:8080/health
```

It leads the link `current` to the new folder, restarts the service and waits up to a minute for an answer. When there is none, it shows the log,
leads the link back, and starts the old version again.

![update.sh has four steps. It checks whether the folder is there, whether only root can change it, and whether no other update runs. It leads the link current to 1.1.0. It restarts the service: SIGTERM to 1.0.0, then 1.1.0 starts. It asks /health every second for up to a minute. When a check fails, nothing has changed, and the exit code is 2. With an answer, 1.1.0 runs, and the exit code is 0. Without one, it shows the log, leads current to 1.0.0 again and restarts, and the exit code is 1](../diagrams/update-by-hand.png)

To go back later, run the same line with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do). Keep the last three versions, and delete older ones.

### In detail: update.sh

1. **It checks first.** The folder of the version exists, is not empty, and belongs to root, and nobody else can write to it. Only one update runs at a
   time: the lock is `/run/my-app-update.lock`.
2. **It changes the link in one step.** It creates a new link `current.new`, and renames it to `current`. There is no moment without a version.
3. **It runs `systemctl restart my-app`,** and then asks the address once a second with `curl --fail`. A status code of 400 or more counts as no
   answer, and so does an answer that takes longer than five seconds. A redirect counts as an answer, so do not take an address that sends people to a
   sign-in page.
4. **Without an answer, it goes back:** the last 20 lines of the log, the link to the old folder, a restart. The same happens when the connection is lost
   or you press Ctrl+C.

A slow start needs more time. The number of seconds is the fourth value: `update.sh my-app 1.1.0 http://127.0.0.1:8080/health 180`. The exit code is 0
when the new version runs, 1 when the old one is back, and 2 when nothing was changed.

## 7 A backup every night

A backup on the same server is lost together with it. This one goes to another place.

**You need a storage that is not on this server**, for example an S3 bucket of a cloud provider, with an access key for it. Create it first. In
`restic.env` you then write three things: the address of the storage, the access key, and a long password that you make up yourself.
[restic](https://restic.net), the backup program, encrypts everything with this password before it leaves the server. The line with `restic init` below
prepares the empty storage. It is needed only once, and without it every backup fails.

The [example](../../examples/files-backup/restic.env.example) shows the lines of `restic.env`. Write the values without quotes:

```bash
sudo apt-get install -y restic                    # RHEL family: sudo dnf install -y epel-release, then restic with dnf
sudo mkdir -p /etc/my-app-backup
sudo chmod 700 /etc/my-app-backup
sudo touch /etc/my-app-backup/restic.env
sudo chmod 600 /etc/my-app-backup/restic.env
sudoedit /etc/my-app-backup/restic.env
```

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/linux/my-app-backup.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now my-app-backup.timer
sudo systemd-run --wait --pipe --collect -p EnvironmentFile=/etc/my-app-backup/restic.env /usr/bin/restic init      # only once
sudo systemctl start my-app-backup                # a run right now
```

The time is in the `.timer`, and what is saved in the `.service`: change both as you need them.

**It worked when** `systemctl status my-app-backup` says `status=0/SUCCESS`, and the files come back on another computer:
[step 3 of Go live](go-live-linux.md#3-bring-the-backup-back-on-another-computer). Keep a copy of `restic.env` somewhere else: without its password,
nobody can read the backup.

**A database** that writes at this moment cannot be copied as files. Let it write a dump first: one file with all of its data. For PostgreSQL on the
same server, add this line to `/etc/systemd/system/my-app-backup.service`, above the first `ExecStart=`, with the name of your database in the place
of `my_database`:

```text
ExecStartPre=/bin/sh -c 'umask 077; runuser -u postgres -- pg_dump --format=custom my_database > /var/lib/my-app/database.dump'
```

Then run `sudo systemctl daemon-reload`, and start the backup once more. When the dump fails, the backup stops with an error, and nothing is saved that
night. A managed database of a cloud makes its own backups. Look for how long it keeps them.

### In detail: the backup

- **`my-app-backup.timer`** starts the service every night at 03:00. With `Persistent=true`, a run that was missed because the server was off comes
  soon after the next start. `systemctl list-timers my-app-backup.timer` shows the next one.
- **What is saved:** `/var/lib/my-app`, `/opt/my-app/my-app.env` and `/etc/systemd/system/my-app.service`. The program itself is not in it: keep the
  files of each version, or build it again.
- **What stays:** the last backup of each of the last 14 days, and one for each of the last 6 months
  (`restic forget --keep-daily 14 --keep-monthly 6 --prune`). restic saves only the parts of a file that are new, so many backups need little space.
- **Each run also reads 5 % of the stored data back** (`restic check --read-data-subset=5%`), so that a damaged storage is noticed.
- **The dump** is written by `pg_dump` as the user `postgres`, into a file that only root can read. This puts it back into the database, and replaces
  what is in there:

```text
sudo cat database.dump | sudo -u postgres pg_restore --clean --if-exists --dbname=my_database
```

## 8 HTTPS, and then go live

Until now, only the server itself reaches the application. Two pages are left:

1. **HTTPS**, with [nginx](https.md), or with [Apache](https-apache.md) when it already runs on this server.
2. **[Go live on Linux](go-live-linux.md)**: a safe server, a message when it is down, the restore of the backup, and `production-check.sh`, which
   shows what is still missing.

## 9 Remove it

The data stays in `/var/lib/my-app`, and the passwords and versions in `/opt/my-app`:

```bash
sudo systemctl disable --now my-app
sudo systemctl disable --now my-app-backup.timer      # when you did step 7
sudo rm -f /etc/systemd/system/my-app.service /etc/systemd/system/my-app-backup.service /etc/systemd/system/my-app-backup.timer
sudo systemctl daemon-reload
```

When you are sure that nobody needs the rest: delete these two folders, `/etc/my-app-backup` and `/var/cache/my-app-backup`, then `sudo userdel my-app`.

## When it does not start

`sudo journalctl -u my-app -n 50` shows why.

| You see | Do this |
|---|---|
| `status=203/EXEC` | The program in `ExecStart` is not there, or not executable. `sudo chmod +x` helps for a program of your own. nvm and SDKMAN install into a home folder, which the service cannot see: install the runtime for the whole system |
| `status=200/CHDIR` | `current` leads to a folder that does not exist: `sudo ls -l /opt/my-app`. Or the account cannot open it: `sudo chgrp my-app /opt/my-app`, then `sudo chmod 750 /opt/my-app` and `sudo chmod 755 /opt/my-app/releases` |
| "Permission denied" when you look into `/opt/my-app` | That is how it should be: the folder is closed for ordinary users. Use `sudo`, for example `sudo ls /opt/my-app/releases` |
| `status=217/USER` | The account is missing: step 2 |
| "Read-only file system" or "Permission denied" | The program writes somewhere else. Let it write to `/var/lib/my-app`, [the folder in `DATA_FOLDER`](../prepare-app.md#5-data-goes-into-one-folder), or add `ReadWritePaths=/opt/my-app/logs` and give the folder to the account: `sudo chown my-app /opt/my-app/logs` |
| "Permission denied" on port 80 | Take 8080, and let the reverse proxy have port 80 |
| "Operation not permitted" | One of the protections is too strict for this program. Put a `#` in front of `SystemCallFilter=` first, then try the others one by one. [What each one does](../hardening.md) |
| Works by hand, but not as a service | It runs without your variables and your home folder. Put what it needs into `Environment` |
