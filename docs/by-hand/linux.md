# Deploy on Linux

Your program runs as a systemd service, step by step. systemd is the part of Linux that starts programs together with the server, and starts them
again after a crash. A service is a program that it looks after, and a unit is the file that describes this service. For each step there is a ready
file or a small script in the folder [`by-hand/linux`](../../by-hand/linux): you copy it, change a few lines, and see what happens. About 30 minutes.
Then come [HTTPS](https.md) and [Go live on Linux](go-live-linux.md), and your application is ready for its users.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Linux service with one command](../deploy/linux-service.md).

**You need**

- an application that is [prepared for a server](../prepare-app.md),
- a server with systemd (Ubuntu, Debian, Rocky, AlmaLinux, RHEL), and an account on it that may use `sudo`. You only have `root`?
  [Create your own account](../first-app.md#your-own-account-on-the-server) first,
- `git` and `curl` on the server: `sudo apt-get install -y git curl`, or with `dnf` on Rocky, AlmaLinux and RHEL,
- the runtime of your language on the server, the program that runs yours: the ASP.NET Core runtime, Node.js, Java or Python.
  [How to install it for the whole system](#in-detail-the-runtime). Go, Rust and .NET programs with everything included need none,
- a database, when your application uses one. [Your database](#your-database) shows how to get it.

The example is a .NET application called `my-app` on port 8080.

![Users come over HTTPS to nginx or Apache, which passes them to the version that runs. systemd reads my-app.service and the passwords, and starts the version to which the link current points, as the user my-app. This user can read the program but not change it, and writes only to /var/lib/my-app. Other users can open neither of them. A backup takes this folder to another place every night](../diagrams/by-hand-linux.png)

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

**Node.js** has nothing to build. Put your files into `publish`, together with `package.json` and `package-lock.json`, but without `node_modules`: some
packages have parts that fit only to one system. After `scp`, install the packages on the server, for every version again. Step 2 then copies them
together with your program:

```text
ssh you@SERVER 'cd /tmp/publish && npm ci --omit=dev'
```

### In detail: the runtime

The service cannot open your home folder. nvm and SDKMAN install into it, so do not use them here. `command -v node` has to print a path such as
`/usr/bin/node`.

| | How to install it |
|---|---|
| .NET | The package `aspnetcore-runtime-10.0`. [Where your system gets it from](https://learn.microsoft.com/dotnet/core/install/linux) |
| Node.js | The version of your system is often old: Debian 13 has 20, which gets no more updates. The packages of [NodeSource](https://github.com/nodesource/distributions) are newer. The commands are below |
| Java | `default-jre-headless` on Ubuntu and Debian, `java-21-openjdk-headless` on the others |
| Python | It is there already. Ubuntu and Debian also need `python3-venv` |

This installs Node.js 24. The script adds the package source of NodeSource, and runs as root, so look at it first. On Rocky, AlmaLinux and RHEL, the
address begins with `https://rpm.nodesource.com`, and the last line is `sudo dnf install -y nodejs`:

```text
curl -fsSL -o nodesource.sh https://deb.nodesource.com/setup_24.x
less nodesource.sh
sudo bash nodesource.sh
sudo apt-get install -y nodejs
```

`npm ci` installs exactly the versions in `package-lock.json`. A package can run a script of its own while it is installed. In `/tmp/publish`, this
script has your rights, and not those of root. When you have to do it in the folder of the version, only root gets in:
`sudo sh -c 'cd /opt/my-app/releases/1.0.0 && npm ci --omit=dev'`.

## 1 Get the toolkit

**From here on, you type everything on the server**, after `ssh you@SERVER`. `sudoedit` opens a file in an editor. Mostly it is `nano`: Ctrl+O and
Enter save, Ctrl+X leaves. When there is no help at the bottom of the window, it is `vi`: press `i` to write, then Esc. `:wq` and Enter save and
leave, `:q!` and Enter leave without saving.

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
folder of its own, and the link `current` points to the one that runs:

```bash
sudo useradd --system --user-group --no-create-home --home-dir /var/lib/my-app --shell /usr/sbin/nologin my-app
sudo install -d -m 750 -o root -g my-app /opt/my-app              # only root and my-app can open this folder
sudo install -d -m 755 /opt/my-app/releases /opt/my-app/releases/1.0.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.0.0/
sudo chown -R root:root /opt/my-app/releases/1.0.0
sudo chmod -R u=rwX,go=rX /opt/my-app/releases/1.0.0
sudo ln -sfn releases/1.0.0 /opt/my-app/current
```

**It worked when** the first line shows `current -> releases/1.0.0`, the second one your files, and the third one, without `sudo`, "Permission denied":

```text
sudo ls -l /opt/my-app
sudo ls /opt/my-app/current/
ls /opt/my-app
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

### In detail: the commands

| In the command | Means |
|---|---|
| `useradd --system --user-group` | An account for a program, with a group of the same name. It has no password |
| `--no-create-home`, `--shell /usr/sbin/nologin` | It gets no home folder, and nobody can sign in with it |
| `install -d -m 750 -o root -g my-app` | Creates a folder with these rights. It belongs to `root`, and to the group `my-app` |
| `750` | Three numbers for the owner, the group and all others. 7 is read, write and open, 5 is read and open, 0 is nothing |
| `chown -R root:root` | Everything in the folder belongs to root |
| `chmod -R u=rwX,go=rX` | root can change the files, and everybody who gets there can read them. The large `X` lets people open folders, and does not make every file a program |
| `ln -sfn releases/1.0.0 /opt/my-app/current` | Creates the link `current`, or changes it when there is one |

## Your database

Does your application use none? Go on with step 3. Otherwise, there are two good places for it:

- **A managed database of your cloud.** The company runs it, updates it and makes backups. Create one with PostgreSQL, and let only this server
  connect to it. You get an address, a user and a password.
- **PostgreSQL on this server.** It costs nothing more, and only programs on this server reach it. The updates come with those of the system, and the
  backup is your work.

For the second one, on Ubuntu and Debian. `createuser` asks for a password that you make up. Take only letters and digits, because other characters have
a meaning in an address. `openssl rand -hex 24` makes a good one:

```text
sudo apt-get update && sudo apt-get install -y postgresql
sudo -u postgres createuser --pwprompt my_app              # the user of your application in the database
sudo -u postgres createdb --owner=my_app my_database
```

Rocky, AlmaLinux and RHEL need [some lines more](#in-detail-postgresql-on-rocky-almalinux-and-rhel).

**It worked when** `psql -h 127.0.0.1 -U my_app my_database` asks for the password and lets you in. `\q` leaves it. In step 3, your application gets
one of these lines. With a managed database, the address of your cloud stands in the place of `127.0.0.1`:

| Your application | The line in `my-app.env` |
|---|---|
| Node.js, Python | `DATABASE_URL=postgres://my_app:PASSWORD@127.0.0.1:5432/my_database` |
| .NET | `ConnectionStrings__Default=Host=127.0.0.1;Username=my_app;Password=PASSWORD;Database=my_database` |

**The database is still empty.** Its tables come from your migrations, the files in your project that describe them. Many applications run them when they
start. If yours does not, run them before step 5. For the backup, add [one line in step 7](#7-a-backup-every-night), because a database is not in the
data folder.

### In detail: PostgreSQL on Rocky, AlmaLinux and RHEL

The package creates no database files, and does not start. And it does not accept passwords at first: in `pg_hba.conf`, the list of who may sign in
and how, the word `ident` asks for the name of the Linux user. The error is then "Ident authentication failed for user". `scram-sha-256` asks for the
password:

```text
sudo dnf install -y postgresql-server
sudo postgresql-setup --initdb
sudo sed -i '/^host/s/ident$/scram-sha-256/' /var/lib/pgsql/data/pg_hba.conf
sudo systemctl enable --now postgresql
sudo -u postgres psql -c "alter system set password_encryption = 'scram-sha-256'"      # only version 9 needs this line and the next
sudo systemctl reload postgresql
```

Then go on with `createuser`.

## 3 Write the passwords

They get a file that only root can read. systemd hands them to the program as variables:

```bash
sudo touch /opt/my-app/my-app.env
sudo chmod 600 /opt/my-app/my-app.env
sudoedit /opt/my-app/my-app.env          # one NAME=value in each line, without spaces around the =
```

Write what your application reads, such as the line of [your database](#your-database), and keep a copy in your password manager. It has no passwords?
Create the file anyway, and leave it empty: without it, the service does not start.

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
| `Restart=always`, `RestartSec=5` | Starts the program again five seconds after it has ended, also when it ended without an error. The only exception is the exit code 78, below |
| `StartLimitIntervalSec=0` | Tries again for as long as it takes. Without this line, systemd gives up after five quick failures |
| `TimeoutStopSec=30` | Sends the signal `SIGTERM` at a stop. A program that still runs after 30 seconds is ended with `SIGKILL` |
| `SuccessExitStatus=143` | 143 is 128 + 15, the number of `SIGTERM`. .NET and Java end like this after an ordinary stop, so it is no error |
| `RestartPreventExitStatus=78` | 78 means that a setting is wrong or missing. systemd then does not start the program again, so the message is the last line of the log. [How your program ends like this](../prepare-app.md#a-complete-example) |
| `StateDirectory=my-app`, `StateDirectoryMode=0750` | Creates `/var/lib/my-app` for the account at the start. Other users cannot open it |
| `ProtectSystem=strict` and all lines below it | The sandbox: a list of rights that the program does not get. [Each line, why it is there, and what to do when it is in the way](../hardening.md#programs-on-linux) |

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

Build the new version, and copy it to `/tmp/publish` with the same commands as
[before step 1](#before-step-1-build-it-and-copy-it-to-the-server). Then give it a folder of its own while the old one still runs:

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

It changes the link `current` so that it points to the new folder, restarts the service, and waits up to a minute for an answer. When there is none, it
shows the log, points the link to the old folder, and starts the old version again. Does your application have
[two addresses](../prepare-app.md#start-with-one-address-then-add-a-second)? Then take `/health/ready` here.

![update.sh has four steps. It checks whether the folder is there, whether only root can change it, and whether no other update runs. It changes the link current so that it points to 1.1.0. It restarts the service: SIGTERM to 1.0.0, then 1.1.0 starts. It asks /health every second for up to a minute. When a check fails, nothing has changed, and the exit code is 2. With an answer, 1.1.0 runs, and the exit code is 0. Without one, it shows the log, points current to 1.0.0 again and restarts, and the exit code is 1](../diagrams/update-by-hand.png)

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

**You need a storage that is not on this server**, for example an S3 bucket of a cloud provider, with an access key for it. Create it first.
[restic](https://restic.net), the backup program, encrypts everything before it leaves the server. The commands below copy an example of its settings,
`restic.env`, and open it. Fill in three things, without quotes: the address of the storage, the access key, and a long password that you make up:

```bash
sudo apt-get install -y restic                    # RHEL family: sudo dnf install -y epel-release, then restic with dnf
sudo mkdir -p /etc/my-app-backup
sudo chmod 700 /etc/my-app-backup
sudo test -e /etc/my-app-backup/restic.env ||      # an existing one stays as it is
  sudo install -m 600 /opt/production-toolkit/examples/files-backup/restic.env.example /etc/my-app-backup/restic.env
sudoedit /etc/my-app-backup/restic.env
```

Then start the backup. `restic init` prepares the empty storage. It is needed only once, and without it every backup fails:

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
ExecStartPre=/bin/sh -c 'umask 077; runuser -u postgres -- pg_dump --format=custom my_database > /var/lib/my-app-backup/database.dump'
```

Then run `sudo systemctl daemon-reload`, and start the backup once more. When the dump fails, the backup stops with an error, and nothing is saved that
night. A managed database of a cloud makes its own backups. Look for how long it keeps them.

### In detail: the backup

- **`my-app-backup.timer`** starts the service every night at 03:00. With `Persistent=true`, a run that was missed because the server was off comes
  soon after the next start. `systemctl list-timers my-app-backup.timer` shows the next one.
- **What is saved:** `/var/lib/my-app`, `/opt/my-app/my-app.env`, `/etc/systemd/system/my-app.service`, and `/var/lib/my-app-backup` with the dump of
  the database. The program itself is not in it: keep the files of each version, or build it again.
- **What stays:** the last backup of each of the last 14 days, and one for each of the last 6 months
  (`restic forget --keep-daily 14 --keep-monthly 6 --prune`). restic saves only the parts of a file that are new, so many backups need little space.
- **Each run also reads 5 % of the stored data back** (`restic check --read-data-subset=5%`), so that a damaged storage is noticed.
- **The dump** is written by `pg_dump` as the user `postgres`, into `/var/lib/my-app-backup`, a folder that only root can open. It
  must not be the data folder: your application could put a link there, and root would write to wherever it points. This puts the dump back into the
  database, and replaces what is in there:

```text
sudo cat database.dump | sudo -u postgres pg_restore --clean --if-exists --dbname=my_database
```

## 8 HTTPS, and then go live

Until now, only the server itself reaches the application. Two pages are left:

1. **HTTPS**, with [nginx](https.md), or with [Apache](https-apache.md) when it already runs on this server.
2. **[Go live on Linux](go-live-linux.md)**: a safe server, a message when it is down, the restore of the backup, and `production-check.sh`, which
   shows what is still missing.

![Users type app.example.com, and DNS turns the name into the address of your server. The firewall lets in ports 80 and 443, and SSH for you. nginx does HTTPS and passes the requests to your program on 127.0.0.1:8080, which systemd starts as its own user. The program uses a data folder and a database, and a backup job copies them every night to a place that is not on this server. Monitoring asks from outside, and writes to you. Three pages set this up: Deploy on Linux the program, its user, systemd, the data folder and the backup, HTTPS with nginx the name and the certificate, and Go live on Linux the firewall, the monitoring and the restore](../diagrams/linux-way.png)

## 9 Remove it

The data stays in `/var/lib/my-app`, and the passwords and versions in `/opt/my-app`:

```bash
sudo systemctl disable --now my-app
sudo systemctl disable --now my-app-backup.timer      # when you did step 7
sudo rm -f /etc/systemd/system/my-app.service /etc/systemd/system/my-app-backup.service /etc/systemd/system/my-app-backup.timer
sudo systemctl daemon-reload
```

When you are sure that nobody needs the rest: delete these folders, `/etc/my-app-backup`, `/var/lib/my-app-backup` and `/var/cache/my-app-backup`, then `sudo userdel my-app`.

## When it does not start

`sudo journalctl -u my-app -n 50` shows why.

| You see | Do this |
|---|---|
| `status=203/EXEC` | The program in `ExecStart` is not there, or not executable. `sudo chmod +x` helps for a program of your own. nvm and SDKMAN install into a home folder, which the service cannot see: install the runtime for the whole system |
| `status=200/CHDIR` | `current` points to a folder that does not exist: `sudo ls -l /opt/my-app`. Or the account cannot open it: `sudo chgrp my-app /opt/my-app`, then `sudo chmod 750 /opt/my-app` and `sudo chmod 755 /opt/my-app/releases` |
| "Permission denied" when you look into `/opt/my-app` | That is how it should be: the folder is closed for ordinary users. Use `sudo`, for example `sudo ls /opt/my-app/releases` |
| `status=217/USER` | The account is missing: step 2 |
| "Read-only file system" or "Permission denied" | The program writes somewhere else. Let it write to `/var/lib/my-app`, [the folder in `DATA_FOLDER`](../prepare-app.md#5-data-goes-into-one-folder), or add `ReadWritePaths=/opt/my-app/logs` and give the folder to the account: `sudo chown my-app /opt/my-app/logs` |
| "Permission denied" on port 80 | Take 8080, and let the reverse proxy have port 80 |
| "Operation not permitted" | One of the protections is too strict for this program. Put a `#` in front of `SystemCallFilter=` first, then try the others one by one. [What each one does](../hardening.md) |
| Works by hand, but not as a service | It runs without your variables and your home folder. Put what it needs into `Environment` |
