# Go live on Linux

Your application runs, has HTTPS and a backup. This page brings it from there to the first users: a safe server, a message when something is
down, a backup that has come back once, and a check that shows what is still missing. About an hour. The picture shows all parts, and which page sets up
which one. This is the third page:

![Users type app.example.com, and DNS turns the name into the address of your server. The firewall lets in ports 80 and 443, and SSH for you. nginx does HTTPS and passes the requests to your program on 127.0.0.1:8080, which systemd starts as its own user. The program uses a data folder and a database, and a backup job copies them every night to a place that is not on this server. Monitoring asks from outside, and writes to you. Three pages set this up: Deploy on Linux the program, its user, systemd, the data folder and the backup, HTTPS with nginx the name and the certificate, and Go live on Linux the firewall, the monitoring and the restore](../diagrams/linux-way.png)

It goes on where these pages end: [Deploy on Linux](linux.md) or [Deploy with Docker](docker.md), and then HTTPS with [nginx](https.md) or
[Apache](https-apache.md). It is for the way without a `service.conf`. With one, `sudo ./toolkit.sh audit my-app` does the check of step 4, and
[Production on a Linux server](../production/linux.md) has the other steps.

**You need** `sudo`, a key for SSH (step 1 shows how to create one), the console of your provider in case SSH fails, and a place for the monitoring
that is not this server.

![The page for your platform ends with an application that runs, has HTTPS and a backup. Go live has six steps: a safe server, a message when it is down, the backup comes back on another computer, the check, the first users, and what to do every month](../diagrams/go-live.png)

## 1 Make the server safe

**Updates that install themselves.** Most servers are taken over through mistakes that were repaired long ago.

Ubuntu and Debian:

```bash
sudo apt-get update
sudo apt-get install -y unattended-upgrades
printf '%s\n' 'APT::Periodic::Update-Package-Lists "1";' 'APT::Periodic::Unattended-Upgrade "1";' |
  sudo tee /etc/apt/apt.conf.d/20auto-upgrades
```

Rocky, AlmaLinux and RHEL:

```bash
sudo dnf install -y dnf-automatic
sudo systemctl enable --now dnf-automatic-install.timer
```

**A firewall that lets three ports in.** When your cloud has a firewall in front of the server, set it up as well, and allow SSH there only
from your network.

Ubuntu and Debian:

```bash
sudo apt-get install -y ufw
sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw --force enable
```

Rocky, AlmaLinux and RHEL, where the firewall lets SSH in already. Some clouds leave it out of their images, so the first line installs it:

```bash
sudo dnf install -y firewalld
sudo systemctl enable --now firewalld
sudo firewall-cmd --permanent --add-service=http --add-service=https
sudo firewall-cmd --reload
```

**Does your SSH listen on another port than 22?** Then allow that one before you switch the firewall on, or you lock yourself out:
`sudo ufw allow 2222/tcp`, or `sudo firewall-cmd --permanent --add-port=2222/tcp`. **Does Docker run already?** Restart it after the firewall has
started for the first time, because its own rules are gone then: `sudo systemctl restart docker`.

**SSH only with keys, and not as root.** Passwords are guessed around the clock. A key is a pair of files: the private one stays on your computer, and
the public one, `id_ed25519.pub`, goes to the server, into the file `~/.ssh/authorized_keys` of your account. You have none yet? On your computer:

```text
ssh-keygen -t ed25519
ssh-copy-id you@app.example.com            # adds the public one. Windows does not have this command: add the line to the file yourself
ssh -o PasswordAuthentication=no you@app.example.com           # has to let you in: this uses only the key
```

Before you run the next block, sign in once with your key, with an account of your own that may use `sudo`. Otherwise you lock yourself out. You have
only used `root` until now? [Create your own account](../first-app.md#your-own-account-on-the-server) first.

```bash
printf '%s\n' 'PermitRootLogin no' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' |
  sudo tee /etc/ssh/sshd_config.d/00-hardening.conf
sudo sshd -t && sudo systemctl reload "$([ -e /etc/debian_version ] && echo ssh || echo sshd)"
```

The name starts with `00`, because SSH takes the first value that it finds. **Leave this window open**, and check in a second one that you
still get in.

**Logs that survive a restart**, so that you can see why the server went down:

```bash
sudo mkdir -p /var/log/journal
sudo systemctl restart systemd-journald
```

The check in step 4 looks at all of this again.

## 2 Get a message when something is down

![On your server are the application, the backup and the disk. The monitoring is on another computer. It asks the application at /health every minute. The backup calls it after each success, and an agent sends it how full the disk is. When there is no answer, no call since yesterday, or a disk that is more than 80 % full, you get a mail or a message on your phone](../diagrams/alerts.png)

The monitoring has to be somewhere else, because a server that is down cannot tell you so.

| Question | Who asks |
|---|---|
| Does it answer? | A check **from outside**, every minute, on `https://app.example.com/health`. With [two addresses](../prepare-app.md#start-with-one-address-then-add-a-second), take `/health/ready`, which also notices that the database is away. It should also warn before the certificate ends. [Uptime Kuma](https://github.com/louislam/uptime-kuma) on another server does it, and so do the services of the clouds |
| Did the backup run? | A check that expects a call after every backup, and complains when none comes: a "push" monitor in Uptime Kuma, or [healthchecks.io](https://healthchecks.io) |
| Is the disk full? | The agent of your cloud or your company. Let it warn at 80 %: a full disk is a frequent reason why everything stops |

For the second one, the monitoring gives you an address. Write it into the line `ExecStartPost` of the backup, and remove the `#` in front of it:

```bash
sudoedit /etc/systemd/system/my-app-backup.service
sudo systemctl daemon-reload
sudo systemctl start my-app-backup                # the monitoring shows the call now
```

**With Docker** there are two jobs, and each needs an address of its own. With one for both, nobody would notice when only the first one fails. Do the
same with `my-app-offsite`.

**It worked when** a failure on purpose reaches a person. Tell the others before you do it. Stop the application, wait for the message, and start
it again:

```text
sudo systemctl stop my-app              # with Docker: cd /opt/my-app && sudo docker compose stop
sudo systemctl start my-app             # with Docker: sudo docker compose start
```

**The log is only on this server.** When the server is broken, you cannot read it, and somebody who breaks in can delete it. If you need it also then,
let an agent send it to another computer.

## 3 Bring the backup back on another computer

A backup that nobody has restored is a hope. Take a computer with [restic](https://restic.net), and your copy of `restic.env`. After a fire, this
copy, the backup and the program from your build are all that you would have left.

![The server is gone. You still have the backup in another place with the data, the passwords and the service file, restic.env in your password manager, without which nobody can open the backup, and the program, which you build again or have a copy of. On a new server, restic restore brings back the files, you follow the guide as the first time, copy the data back and start the service. Then you change the address in DNS](../diagrams/restore.png)

The first line reads the file without running what is in it:

```bash
while IFS= read -r line || [ -n "$line" ]; do case $line in [A-Z]*) export "$line" ;; esac; done < restic.env
restic snapshots
restic restore latest --target ./restored
```

Now set up the application there with these files, and measure the time. This is how long you are down when the server is gone.

**The copy must not work with real data.** `my-app.env` still has the address of the real database, and the passwords with which the application sends
mail to your customers. So change this file before the first start.

**A Linux service.** The program itself is not in the backup. Build the same version again, or keep the files of each version in another place. Then:

1. Follow [Deploy on Linux](linux.md) to the end of step 2.
2. Bring the passwords and the unit back. In the editor, write the address of a database for this test, and take out the passwords for mail, payments
   and other services:

   ```text
   sudo install -m 600 restored/opt/my-app/my-app.env /opt/my-app/my-app.env
   sudoedit /opt/my-app/my-app.env
   sudo install -m 644 restored/etc/systemd/system/my-app.service /etc/systemd/system/
   ```

3. Bring the data back. The first line creates the folder, because it does not exist before the first start:

   ```text
   sudo install -d -m 750 -o my-app -g my-app /var/lib/my-app
   sudo cp -r restored/var/lib/my-app/. /var/lib/my-app/
   sudo chown -R my-app:my-app /var/lib/my-app
   ```

4. Is there a file `restored/var/lib/my-app-backup/database.dump`? Create a user and an empty database with the same names as before, as in
   [Your database](linux.md#your-database), and fill it:

   ```text
   sudo cat restored/var/lib/my-app-backup/database.dump | sudo -u postgres pg_restore --clean --if-exists --dbname=my_database
   ```

5. Go on with [step 5](linux.md#5-start-it), which starts it.

**Docker.** Copy `restored/opt/my-app` to `/opt/my-app`, change `my-app.env` in the same way, start it, and give the newest file in
`restored/var/backups/my-app` to `restore.sh`.

**It worked when** you see your data in the application. Then delete the copy and the folder `restored`, with the passwords in them.

**Protect the backup from this server.** Somebody who takes it over finds the keys in `restic.env`. Let the storage refuse to delete for some
weeks (object lock), or keep old versions.

## 4 Run the check

It changes nothing. The address is the one that your visitors use:

```bash
sudo /opt/production-toolkit/by-hand/linux/production-check.sh my-app https://app.example.com/health
```

```text
my-app
  ok    It runs
  ok    It starts with the server
  ok    It listens only on this server
What visitors see
  ok    The certificate is good for more than 14 days
This server
  FIX   SSH accepts passwords, which can be guessed
        Sign in with a key, and then set: PasswordAuthentication no
```

`FIX` is something to repair, and the line below says how. `LOOK` is something that a script cannot know. Repeat it until there is no `FIX` left, or until
you have written down why one of them stays. The exit code is 0 when there is nothing to fix, 1 when there is something, and 2 when the check could not
run, so a job can run it too.

**Is every port closed that should be?** Only another computer can tell. It has to show 22, 80 and 443, and nothing else: `nmap -Pn app.example.com`.

## 5 Before the first users

A line without a proof is not done:

| Done when | Proof |
|---|---|
| The check has no `FIX` | Step 4 |
| It comes back after a restart | `sudo reboot`, then the address answers without anybody touching the server |
| A bad version does no harm | `update.sh` with a broken version on a test server: it ends with exit code 1, and the old version answers |
| The backup can be restored | Step 3, not older than three months |
| The backup survives an intruder | The storage refuses to delete with the keys of `restic.env` |
| A message reaches a person | The failure on purpose in step 2 |
| It holds the expected load | A load test on a test server, with `systemd-cgtop` or `docker stats` next to it |
| Somebody is responsible | The names, and what to do for each message, are written down where the person on call finds them |

## 6 Every month

- Run the check of step 4 again.
- Restart the server when an update waits for it. On Ubuntu and Debian the check says so, on the RHEL family `sudo dnf needs-restarting -r`. Try
  it on a test server first.
- Delete old versions and images, and keep the last three.
- Every three months, step 3.

## When this is not enough

- **A server that fails must not be noticed:** [Several servers](../production/several-servers.md), or [Kubernetes](kubernetes.md).
- **Updates from a pipeline:** let it copy the files, and run `update.sh` over SSH, with a key that may do nothing else. The script `deploy.sh` for that
  works with a `service.conf`: [Update from a pipeline](../production/linux.md#10-update-from-a-pipeline).
- **A firewall list, a proxy, certificates of your own:** [In a company](../production/company.md).
- **Hardening after a standard, audit logs, encrypted disks:** these are the rules of your company, and no page here decides them.

**What was tested:** a test runs the commands of steps 1 to 4 on Ubuntu, Debian and Rocky Linux, with stand-ins for the installation of packages and for the
firewall. It does not cover a monitoring from outside, a restart of the server, and storage in a cloud.
