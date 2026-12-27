# In a company

The other guides end with an application that runs. In a company, much of the work lies around it: other teams open the ports,
the way to the internet leads through a proxy, certificates come from an authority of your own, and someone sends you the report
of a scanner. This page collects what then comes up, on Linux, Windows, with Docker and on Kubernetes.

![Users reach the application through a load balancer or reverse proxy. The application reaches the database, the company directory and the mail server, and the internet only through a proxy. Registry, vault and certificate authority belong to the company](../diagrams/company.png)

More pictures, also for an application that you host for clients, and how sign-in with Active Directory works: [Plan the infrastructure](../infrastructure.md).

## 1 Ask first, install later

Most of the time before the first day goes into waiting for others. Send these requests before you set up the first server:

| You need | From | Say in the request |
|---|---|---|
| Servers, or a namespace | Platform team | Size, system, staging **and** production |
| A name, such as `app.example.com` | Network team | Where it points, and from where it must be reachable |
| A certificate for this name | Security team | Who renews it, and how: by itself, or by a person with a date |
| Open connections | Firewall team | The list of step 2 |
| A database, and an account for it | Database team | Size, version, how much data may be lost |
| A login with the company accounts | Identity team | The address the login returns to, and the groups that may enter |
| A sender for mails | Mail team | The address of the sender, and how many mails |
| A place for backups and logs | Operations | Size for each day, how long they are kept |

**How large?** Measure in staging, with a load like the real one, and begin with twice the memory of the highest value. Look
again after the first month.

**It worked when** every line has a name and a date.

## 2 The list for the firewall

Users come in at one place. The application goes out to many, and those are forgotten. Write down both directions:

| From | To | Port | For |
|---|---|---|---|
| Users | Load balancer or reverse proxy | 443, and 80 that only leads to 443 | The application |
| Load balancer | Servers | 443 | With [several servers](several-servers.md) |
| Administrators, pipeline | Servers | 22, only from their network | Updates |
| Application | Database | 5432 PostgreSQL, 1433 SQL Server, 3306 MySQL | Data |
| Application | Redis | 6379 | Logins and cache |
| Application | Directory | 636 LDAPS, or 443 for a login over the web | Accounts |
| Application | Mail server | 587 | Mails |
| Servers | Registry, package mirror | 443 | Images and updates |
| Servers | DNS, time server | 53, 123 | Without the right time, certificates and logins fail |
| Servers | Backup, logs, monitoring | Often 443 | Operation |

On Kubernetes, there are two places: `networkPolicy` in the values decides inside the cluster, and the firewall around it usually
sees the address of the **node** and not that of the pod.

**It worked when** each connection was tried **from the server or pod itself**. From your own computer, it takes another way and
proves nothing:

```bash
timeout 5 bash -c '</dev/tcp/db.example.com/5432' && echo open        # Linux, also without extra programs
```

```powershell
Test-NetConnection db.example.com -Port 1433 | Select-Object TcpTestSucceeded
```

## 3 The settings of the application

What a product brings with it is made for the first try. Look for these before the first users come:

| Setting | In production |
|---|---|
| Keys that sign logins and links | Your own, at least 32 random bytes: `openssl rand -base64 48`. The key from the documentation is known to everybody |
| Passwords that came with it | Changed, also that of the first administrator |
| Error pages | No details for users, they show paths and names. The details go to the log |
| Development mode | Off: `ASPNETCORE_ENVIRONMENT`, `NODE_ENV`, `DEBUG` |
| Description of the API, such as Swagger | Off, or only for those who are logged in |
| Cookies | `Secure`, `HttpOnly`, and a session as short as your rules say |
| Public address | Set, and not guessed from the request. It is in links in mails and in the return address of the login |
| Address it listens on | `127.0.0.1` with a proxy on the same server. Otherwise users can go around the proxy |
| Login | With the accounts of the company, so that somebody who leaves is out everywhere |
| Connection to the database | Encrypted, and the certificate is checked: `sslmode=verify-full` for PostgreSQL, `Encrypt=True;TrustServerCertificate=False` for SQL Server |
| Account in the database | One for this application alone, that is no administrator. Better two: one that changes tables during an update, one for the work |
| Log level | `Information` or `Warning`. `Debug` can write passwords and personal data into the log, and fills disks |

**It worked when** a wrong address shows a page without technical details, and the port of the application does not answer from
another computer.

## 4 The way to the internet leads through a proxy

Four programs need to know the proxy, each in its own way. That one of them works says nothing about the others.

| Who | Where |
|---|---|
| Package manager | Debian, Ubuntu: `Acquire::https::Proxy "http://proxy.example.com:3128";` and the same with `http` in `/etc/apt/apt.conf.d/80proxy`. RHEL family: `proxy=http://proxy.example.com:3128` in `/etc/dnf/dnf.conf` |
| Docker, for downloading images | `/etc/docker/daemon.json`, on Windows Server `C:\ProgramData\docker\config\daemon.json`, then restart Docker |
| Your application, as a program or container | `ENV` in `service.conf`, `environment` in Compose, `env` in the values of the chart |
| You, in the shell | `HTTPS_PROXY`, for `curl` and `git` |

```json
{
  "proxies": {
    "http-proxy": "http://proxy.example.com:3128",
    "https-proxy": "http://proxy.example.com:3128",
    "no-proxy": "localhost,127.0.0.1,.example.com"
  }
}
```

```ini
# service.conf
ENV=HTTP_PROXY=http://proxy.example.com:3128
ENV=HTTPS_PROXY=http://proxy.example.com:3128
ENV=NO_PROXY=localhost,127.0.0.1,.example.com
```

- **`NO_PROXY` is the part that goes wrong.** Everything inside the company belongs there: directory, storage, other applications.
  On Kubernetes also `.svc,.cluster.local`. Not every language understands ranges such as `10.0.0.0/8`, so use names.
- **A password for the proxy** belongs in `ENV_FILE` or a Secret, not in `ENV`. Better ask for a rule for the address of the server.
- **Not every language reads these variables.** Java wants `-Dhttps.proxyHost=proxy.example.com -Dhttps.proxyPort=3128`, and Node.js 24
  needs `NODE_USE_ENV_PROXY=1`.
- **The installer asks `HEALTH_URL` directly**, whatever these variables say.

**It worked when** the application reaches its target outside, `docker pull` works, and internal addresses still answer.

## 5 Certificates from your own authority

Browsers on company computers know the authority of the company. Servers and containers do not, and report
`certificate verify failed` or `unable to get local issuer certificate`. The same happens when the proxy opens encrypted
connections to check them. Ask the security team for the root certificate as a file. **Never switch the check off**, not even
"for now": then anybody in between can read along, and nobody switches it on again.

**The server:**

```bash
# Debian, Ubuntu. The name must end with .crt
sudo cp company-ca.crt /usr/local/share/ca-certificates/ && sudo update-ca-certificates
# RHEL family
sudo cp company-ca.crt /etc/pki/ca-trust/source/anchors/ && sudo update-ca-trust
```

```powershell
Import-Certificate -FilePath .\company-ca.crt -CertStoreLocation Cert:\LocalMachine\Root
```

Restart Docker after that, so that it trusts a registry of the company.

**A container** has a list of its own. Give it that of the server, which now has the public authorities and yours. Install again
when the list has changed:

```ini
# service.conf. One of these two lines:
# Debian, Ubuntu
VOLUME=/etc/ssl/certs/ca-certificates.crt:/etc/company-ca.pem:ro
# RHEL family
# VOLUME=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem:/etc/company-ca.pem:ro
ENV=SSL_CERT_FILE=/etc/company-ca.pem
```

**On Kubernetes**, put this file into a ConfigMap, `kubectl create configmap company-ca -n my-app --from-file=ca.pem`, and name it in
the values:

```yaml
extraVolumes:
  - name: company-ca
    configMap: { name: company-ca }
extraVolumeMounts:
  - name: company-ca
    mountPath: /etc/company-ca
    readOnly: true
env:
  - name: SSL_CERT_FILE
    value: /etc/company-ca/ca.pem
```

| Language | Setting |
|---|---|
| Go, .NET on Linux, Python | `SSL_CERT_FILE`. It **replaces** the list, so the file needs the public authorities too |
| Python with `requests` | `REQUESTS_CA_BUNDLE`, the same file |
| Node.js | `NODE_EXTRA_CA_CERTS`, a file with only your authority. It is **added** |
| Java | A trust store: `keytool -importcert`, then `-Djavax.net.ssl.trustStore=...` |

An old authority can be refused all the same: Python 3.13 and later wants the field "key usage" in it, and says
`CA cert does not include key usage extension`. Then the security team has to issue the root certificate again.

**It worked when** the application reaches an internal address with HTTPS, and still one on the internet.

## 6 Servers without internet

Everything comes in through one door, a registry and a package mirror of the company. This is also the better way with internet:
an image that was deleted or changed elsewhere is still there, and a scanner sees everything.

| What | How |
|---|---|
| This toolkit | Download the archive of a commit on a computer with internet, as in step 3 of the guides, and copy it |
| Images | Copy them to your registry, and write its name into `IMAGE`, the Compose file or `image.repository` |
| Images, without a registry | `docker save`, copy, `docker load`. The installers download only what is not there yet |
| Updates of the system | A mirror for `apt` or `dnf`, WSUS for Windows |
| The chart | It is in the toolkit. cert-manager, Gateway and monitoring have charts and images of their own, copy these as well |

```bash
docker pull registry.example.com/my-app:1.4.0                                            # with internet
docker save registry.example.com/my-app:1.4.0 | gzip > my-app-1.4.0.tar.gz
gunzip -c my-app-1.4.0.tar.gz | sudo docker load                                         # on the server
```

**It worked when** a new server can be set up while the internet is blocked. Try an update as well, it needs the same things.

## 7 The report of a scanner

Sooner or later a list with hundreds of findings arrives. Go through it in this order:

1. **Which image or server is it?** In a Compose project, many findings are in the database or cache, not in your application.
2. **Whose is it?** Yours: build again with the newest base image, and many findings go away. A public image: take the newer version.
   A product you bought: ask the vendor. The vendor does not update the database next to the product, that is **your** work.
3. **Can anybody reach it?** Open to the internet, or exploited already: this week. A program that never runs in the container:
   with the next update.
4. **Write down what you accept**, why, and until when. Otherwise the same question comes back each month.

A server that already has `my-app:1.4` does not ask whether there is a newer `my-app:1.4`. A repaired image needs a new version, or its
digest, in the configuration: [Versions](../operations.md#versions).

For the questions of the security team, [Hardening](../hardening.md) lists every setting and why it is there.

**It worked when** each finding has an owner, and a date or a reason.

## 8 Change passwords and keys

Keep a list of everything that ends: what it is, where it is used, who can renew it, and when.

| What | How to change it without a gap |
|---|---|
| Password of the database | Create a second account, change the application to it, delete the first. The next time the other way round |
| Key that signs logins | When the application can hold two: the new one signs, the old one still counts for a while. Otherwise users may have to log in again, so do it in the evening |
| Certificate | Automatically. When a person does it: a warning 30 days before, to a team and not to one person |
| Key of the pipeline | Add the new one on the servers, change the pipeline, remove the old one |
| Key of the backup | `restic key add`, then `restic key remove`. Keep a copy **outside** of the servers: without it, no backup can be read |

After a change in `ENV_FILE`, run the installer again. It starts the application anew and asks `HEALTH_URL`. It cannot bring an old
password back, so the old one has to stay valid until the new one works. With several servers, all of them need the same value.

When somebody leaves the team, or a password was in a chat, a ticket or Git: change it the same day.

**It worked when** you have changed each of them once, in staging, with a description that somebody else followed.

## 9 What to save, and in which order it comes back

| What | Save it? |
|---|---|
| Database | Yes. It often also holds the keys for logins, so a backup is as secret as the passwords |
| Uploaded files | Yes, **after** the database, in the same run: its rows point to these files, and a file too many does no harm. Pause the job that deletes files meanwhile, or stop the application for exact copies |
| `service.conf`, Compose file, values, configuration of the proxy | In Git |
| Passwords, keys, certificates | In the vault, not in the same place as the backup |
| Files that somebody edited on the server, such as templates | Yes. They are easily forgotten |
| Cache, temporary files | No. The application creates them again |

The order when everything is lost:

1. **Stop** all copies of the application, so that nobody writes meanwhile.
2. Install the **same version** that made the backup. An older one may not be able to read it.
3. Bring back the **database**, then the **files** of the same run.
4. Bring back **settings and keys**. With another signing key, users have to log in again.
5. **Empty the cache.** It remembers things that no longer exist.
6. Start **one** copy, look at its log, log in. Then the others.
7. Has the address changed? Then also change the DNS name, the return address of the login and the certificate.

**It worked when** somebody who did not write this description has done it, on other servers. Measure the time: it is the
answer to the question how long you are down.

## 10 An update

| Before | After |
|---|---|
| Read what changed, above all what "breaks", and the versions it needs | The new version answers, on **every** server |
| It ran in staging for some days | The log has no errors that were not there before |
| There is a backup of database and files from today | A person logs in and does the most important thing once |
| No long job is running | The jobs of the night ran |
| Users know when, and somebody knows how to go back | Version, time and name are written down |

Not on a Friday, and never two changes at once: if something breaks, you want to know which one it was.

## 11 The calendar

| When | What |
|---|---|
| Every day, by itself | Backup, check from outside, updates of the system, and an alert when one of them fails |
| Each week | Look at the alerts. One that nobody acts on: repair the cause, or delete it |
| Each month | Restart after updates, staging first. New images. Disk space. Findings of the scanner |
| Each quarter | A restore on another computer. Who still has access? |
| Each year | Step 9 as if everything were lost. End of support of system, database and runtime. The list of step 8 |

**The one page that somebody needs at night:** what the application is for and who owns it, the addresses of all servers, where logs,
passwords and backups are, how to stop, start and go back, what each alert means, and whom to call next. Keep it where it can be
read when the application is down.

## 12 Before the first users

These come in addition to the list in the guide for your platform:

| Done when | Proof |
|---|---|
| Every connection is open | Step 2, tried from the server |
| No key and no password is the one that came with it | Compare with the documentation |
| Users see no technical details | An address that does not exist, and a wrong input |
| The connection to the database is encrypted | PostgreSQL: `SELECT usename, ssl FROM pg_stat_ssl JOIN pg_stat_activity USING (pid);` |
| No check of certificates is switched off | Search the settings for `insecure`, `verify=false` and `TrustServerCertificate=True` |
| Somebody who leaves is out | Block a test account in the directory, then try it |
| Every end date has an owner | The list of step 8 |
| It works without you | Somebody else restarts the application with the page of step 11 |

## What this page does not decide for you

The rules of your company or your industry, such as data protection or ISO 27001, how long logs and backups are kept, and who
approves a change. They come first.

What was tested: that the installers ask `HEALTH_URL` past a proxy, on Linux and Windows, `SSL_CERT_FILE` with an own authority for
`curl` and Python, and that the chart accepts the values of step 5. Not tested: a real company proxy, the settings of the other
languages, and Docker behind a proxy.
