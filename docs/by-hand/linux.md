# Deploy on Linux

Your program as a systemd service, step by step. For each step there is a ready file or a small script in the folder
[`by-hand/linux`](../../by-hand/linux): you copy it, change a few lines, and see what happens. About 30 minutes. Then come [HTTPS](https.md) and
[Go live on Linux](go-live-linux.md), and your application is ready for its users.

There is also a shorter way, in which one file, `service.conf`, describes everything and one command does all steps:
[Linux service with one command](../deploy/linux-service.md).

**You need** a server with systemd (Ubuntu, Debian, Rocky, AlmaLinux, RHEL) and `sudo`. The example is a .NET application called
`my-app` on port 8080, and the files of version 1.0.0 are in `/tmp/publish` on the server.

![systemd reads my-app.service and the passwords, and starts the version to which the link current leads, as the user my-app. This user can read the program but not change it, and writes only to /var/lib/my-app, and a backup takes this folder to another place every night](../diagrams/by-hand-linux.png)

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

Your application has another name, such as `shop`? Write it in the place of `my-app` in every command, and copy the files like this:
`sed 's/my-app/shop/g' FILE | sudo tee TARGET`. A name has up to 31 lower-case letters, digits and hyphens, and starts with a letter.

## 2 Create the account and the folders

The program gets an account that nobody can sign in with. Give every application one of its own: whoever breaks into one of them then cannot
read the data and the passwords of the others. Each version gets a folder of its own, and the link `current` leads to the one
that runs:

```bash
sudo useradd --system --user-group --no-create-home --home-dir /var/lib/my-app --shell /usr/sbin/nologin my-app
sudo install -d -m 755 /opt/my-app /opt/my-app/releases /opt/my-app/releases/1.0.0
sudo cp -r /tmp/publish/. /opt/my-app/releases/1.0.0/
sudo chown -R root:root /opt/my-app/releases/1.0.0
sudo chmod -R u=rwX,go=rX /opt/my-app/releases/1.0.0
sudo ln -sfn releases/1.0.0 /opt/my-app/current
```

The files belong to root, so that the program cannot change itself, and neither can somebody who breaks into it.

## 3 Write the passwords

They get a file that only root can read. systemd hands them to the program as variables:

```bash
sudo touch /opt/my-app/my-app.env
sudo chmod 600 /opt/my-app/my-app.env
sudoedit /opt/my-app/my-app.env          # one NAME=value in each line, without spaces around the =
```

## 4 Copy the service, and change it

```bash
sudo install -m 644 /opt/production-toolkit/by-hand/linux/my-app.service /etc/systemd/system/
sudoedit /etc/systemd/system/my-app.service
```

Two places depend on your application. They are marked with `CHANGE`:

| Your application | `ExecStart=` | `Environment=` |
|---|---|---|
| .NET | `/usr/bin/dotnet MyApp.dll` | `ASPNETCORE_URLS=http://127.0.0.1:8080` |
| .NET with everything included, Go, Rust | `/opt/my-app/current/my-app` | The same, or what your program reads |
| Node.js | `/usr/bin/node server.js` | `HOST=127.0.0.1` and `PORT=8080`, when your code reads them |
| Java with Spring Boot | `/usr/bin/java -jar my-app.jar` | `SERVER_ADDRESS=127.0.0.1` and `SERVER_PORT=8080` |
| Python with gunicorn | `/opt/my-app/current/.venv/bin/gunicorn --bind=127.0.0.1:8080 myapp:app` | |

Create a Python environment on the server, in the folder of its version: `sudo python3 -m venv .venv`. It cannot be copied from
another path.

The rest can stay: it comes back after a crash, has 30 seconds to finish its work, can write only to `/var/lib/my-app`, and everything
else is closed. [What each line does](../hardening.md)

## 5 Start it

```bash
sudo systemd-analyze verify /etc/systemd/system/my-app.service      # prints nothing about my-app when the file is fine
sudo systemctl daemon-reload
sudo systemctl enable --now my-app                                  # now, and after every start of the server
```

**It worked when** the first command says `active (running)`, and the second one answers. `/health` is an example: take an address of your
application that answers without a sign-in and without an error, such as `/`. The update in step 6 asks the same one.

```bash
systemctl status my-app --no-pager
curl --silent --fail --retry 30 --retry-delay 1 --retry-all-errors http://127.0.0.1:8080/health && echo "It answers."
sudo ss -ltn "sport = :8080"                      # 127.0.0.1:8080. With 0.0.0.0 or *, everybody can reach it
```

Its log: `sudo journalctl -u my-app -f`. After a change of `my-app.env`: `sudo systemctl restart my-app`. After a change of the
service file: `sudo systemctl daemon-reload` before it.

## 6 Update, and go back

Copy the new version into a folder of its own while the old one still runs:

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

It leads `current` to the new folder, restarts the service and waits up to a minute for an answer. When there is none, it shows the log
and starts the old version again.

To go back later, run the same line with the old number. The data does not go back with it:
[What a rollback cannot do](../operations.md#what-a-rollback-cannot-do). Keep the last three versions, and delete older ones.

## 7 A backup every night

A backup on the same server is lost together with it. This one goes to another place, encrypted, with [restic](https://restic.net).
The [example](../../examples/files-backup/restic.env.example) shows what to write into `restic.env` for each kind of storage. Write the values without
quotes:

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

**A database** that writes at this moment cannot be copied as files. Let it write a dump into `/var/lib/my-app` first, for example with an
`ExecStartPre=` line that runs `pg_dump`.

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
| `status=200/CHDIR` | `current` leads to a folder that does not exist: `ls -l /opt/my-app`. Or the account cannot open it: `sudo chmod 755 /opt/my-app /opt/my-app/releases` |
| `status=217/USER` | The account is missing: step 2 |
| "Read-only file system" or "Permission denied" | The program writes somewhere else. Let it write to `/var/lib/my-app`, or add `ReadWritePaths=/opt/my-app/logs` and give the folder to the account: `sudo chown my-app /opt/my-app/logs` |
| "Permission denied" on port 80 | Take 8080, and let the reverse proxy have port 80 |
| "Operation not permitted" | One of the protections is too strict for this program. Put a `#` in front of `SystemCallFilter=` first, then try the others one by one. [What each one does](../hardening.md) |
| Works by hand, but not as a service | It runs without your variables and your home folder. Put what it needs into `Environment` |
