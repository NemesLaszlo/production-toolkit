# Several servers

One server is enough for many applications. You need more than one when a broken server must not stop the application, when
an update must not be noticed, or when one server is too slow. This guide shows all ways to do it, on Linux, Windows, with
Docker and with Kubernetes. Most of the work is the same for all of them, and it is in step 2: the application has to be
ready for it.

![Users reach a load balancer, which spreads the requests over the servers. Each one has its reverse proxy and the application. Database, cache and files are shared](../diagrams/several-servers.png)

At the end: [what this guide does not decide for you](#what-this-guide-does-not-decide-for-you). Firewall requests, proxies, own
certificates and servers without internet: [In a company](company.md).

## 1 Choose the way

| Way | What runs on each server | Update | When a server is lost | Good for |
|---|---|---|---|---|
| **Linux servers** and a load balancer | A program, container or Compose project, [as on one server](linux.md) | One server after the other, `rollout.sh` | The others go on. You set up a new one | Two to five servers, a small team |
| **Windows servers** and a load balancer | The same, [with IIS](windows.md) | The same | The same | Applications that need Windows |
| **Docker** on these servers | The same image everywhere, [as on one server](docker.md) | The same | The same | The runtime comes with the image |
| **Kubernetes** | Pods. The cluster decides where | The cluster, pod by pod | The cluster starts the pods on another node | Many applications, a team for the platform |

- **The first three can be mixed**, for example during a move from Windows to Linux. The load balancer only sees HTTPS.
- **Kubernetes** does steps 3 to 7 of this guide by itself. Do steps 1 and 2, then follow the [Kubernetes guide](kubernetes.md).
- **Docker Swarm** also spreads containers over servers. This toolkit has nothing for it: take the Linux way or Kubernetes.
- **A second server that only waits** (active and passive) is a choice too. It is simpler, because only one works at a time,
  and it wastes half of the hardware. In `haproxy.cfg`, add the word `backup` to the line of the second server.

## 2 Is the application ready?

With several servers, each request of a user can reach another one. Everything that an application keeps on its own server is
then missing on the others. Go through this list with the developers. It is the same for Kubernetes.

| What | On one server | With several |
|---|---|---|
| **Database** | Also SQLite, a file on the disk | A database server that all of them use |
| **Logins** (sessions) | In memory | In the database or Redis, or in a signed cookie |
| **Cache** | In memory | Redis, when something must be the same everywhere: a counter of failed logins, a login that begins at one server and ends at another, a token that was revoked |
| **Keys** that sign cookies, tokens and links | Created at the first start | The same on every server. ASP.NET Core calls them data protection keys |
| **Uploaded files** | A folder | Object storage such as S3, or a network folder. Large uploads often arrive in pieces, and each piece can reach another server |
| **Files that somebody edits**, such as templates | A folder | The same shared place, or part of the release |
| **Settings** | One file | The same on every server. A change needs a restart of all of them |
| **Time zone** | Any | The same on every server, best UTC. Otherwise "at 3 o'clock" means different things |
| **Jobs at set times** | Run once | Would run on every server. See step 6 |
| **WebSockets** | Any connection reaches everybody | Messages between servers need a common place, such as Redis |
| **Changes to the database at the start** | One after the other | Two servers can start at once, so one takes a lock and the other waits |

If logins stay in memory for now, the load balancer can send each user to the same server ("sticky sessions"). That is a way
around the problem and no solution: when this server is updated, its users have to log in again.

**It worked when** two copies run on one computer, on two ports and with the same database, and a user can log in at one and
go on at the other.

## 3 The servers

Set up each server with its own guide: [Linux](linux.md), [Windows Server](windows.md) or [Docker](docker.md). Four things
are different:

1. **Database, Redis and files are not on these servers.** They get servers of their own, or your cloud runs them. They now
   are the part that must not fail, so take a database with a second copy that can take over. A Compose project with a database in
   it, such as the example of the Docker guide, must not be copied as it is: each server would have its own data.
2. **The same everywhere:** version, `service.conf`, settings, keys and time zone. Keep `service.conf` in Git, and let
   Ansible or your pipeline copy it. Differences between servers are mistakes that only some users see.
3. **Port 443 is open only for the load balancer**, and port 80 not at all.
4. **The certificate** has the public name, such as `app.example.com`, on every server. Let's Encrypt can only call the load
   balancer, so take certificates from the authority of your company for the servers, or let one place renew the certificate
   and copy it.

The application now sees the address of the load balancer instead of that of the user. nginx and Apache need three lines:
[Another proxy in front](../reverse-proxy.md#another-proxy-in-front). For IIS, change the two lines for `HTTP_X_FORWARDED_FOR`
and `HTTP_X_REAL_IP` in `web.config` to `value="{HTTP_X_FORWARDED_FOR}"`. This is safe only because nobody but the load
balancer can reach the server.

**It worked when** each server answers by itself, asked from the load balancer:

```bash
curl --resolve app.example.com:443:10.0.0.11 --cacert company-ca.pem https://app.example.com/health
```

## 4 The load balancer

It is the only way in, and it has three jobs: HTTPS for the users, spreading the requests, and asking every server every few
seconds whether it can work.

| Choice | When |
|---|---|
| The load balancer of your cloud | You are in a cloud. It has no single server that can fail |
| The one that your company already has (F5, Citrix, ...) | Ask the network team. They need the list of servers, the health check and the certificate |
| HAProxy, with [`reverse-proxy/haproxy`](../../reverse-proxy/haproxy/haproxy.cfg) | You run your own |

Whichever you take, set these:

| Setting | Value | Why |
|---|---|---|
| Health check | `GET /health` every 2 seconds, expects 200. Out after one failure, back after two answers | An update takes a server out without anybody telling the load balancer |
| `/health` | Answers 200 only when the application can work, and also asks the database | A server that runs and cannot work must not get requests |
| Second try | Only for `GET`, at another server | The first request after a server has stopped would otherwise fail. A `POST` that is sent twice can be an order placed twice |
| Headers | `X-Forwarded-For`, `-Proto` and `-Host` are set, and what the client sent is replaced | Anybody could otherwise pretend to have another address |
| To the servers | HTTPS, and the certificate is checked | The network between them belongs to others too |
| Limits | Timeouts and upload limit not lower than those of the servers | Otherwise uploads and WebSockets break in a place where nobody looks |

HAProxy on a Linux server of its own. It needs version 2.8 or later: Ubuntu 24.04, Debian 13, RHEL 10 and newer have it. You need the
certificate for the users with its key, and `company-ca.crt`, the authority that signed the certificates of the servers. For a public
one, write `@system-ca` in the place of its path. `HEALTH` is the address where **your** application answers with 200.

```bash
sudo apt-get install -y haproxy                    # RHEL family: sudo dnf install -y haproxy
sudo sh -c 'umask 077; cat fullchain.pem privkey.pem > /etc/haproxy/app.pem'
sudo install -m 644 company-ca.crt /etc/haproxy/company-ca.pem

HEALTH=/health
sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__CERTIFICATE__|/etc/haproxy/app.pem|' \
    -e 's|__CA__|/etc/haproxy/company-ca.pem|' \
    -e "s|__HEALTH_PATH__|$HEALTH|" \
    -e 's|__SERVER_1__|10.0.0.11:443|' -e 's|__SERVER_2__|10.0.0.12:443|' \
    reverse-proxy/haproxy/haproxy.cfg | sudo tee /etc/haproxy/haproxy.cfg > /dev/null

sudo haproxy -c -f /etc/haproxy/haproxy.cfg && sudo systemctl restart haproxy
```

**One HAProxy is one server that can fail.** Two of them share one address with [keepalived](https://keepalived.org): when the
first stops, the second takes the address within seconds. This guide does not cover it. If you cannot run it, a load balancer
of a cloud or of your company is the better choice.

**It worked when** the application answers through it, and goes on answering while you stop one server:

```bash
while sleep 0.2; do curl -s -o /dev/null -w '%{http_code}\n' https://app.example.com/health; done    # only 200
sudo systemctl stop my-app                         # on one server, meanwhile. Then start it again
```

## 5 Update one server after the other

[`pipeline/rollout.sh`](../../pipeline/rollout.sh) runs in your pipeline and calls one server after the other. Each one needs
the script and the key from step 10 of its guide ([Linux](linux.md#10-update-from-a-pipeline),
[Windows](windows.md#10-update-from-a-pipeline)):

```bash
./pipeline/rollout.sh 1.1.0 deploy@app1.example.com deploy@app2.example.com
```

- **A server is updated as always:** check, exchange, ask `HEALTH_URL`. Meanwhile the load balancer uses the others.
- **The first failure stops everything.** The servers after it are not touched. When the new version did not work, that server has gone
  back to its old one by itself. When the connection was lost, the script says so: look at the server before you go on.
- **One rollout at a time.** Two at once could undo each other. Pipelines have a setting for it, such as `concurrency` in GitHub
  Actions.
- **To go back everywhere**, run the same line with the old version.

For some minutes, **both versions work at the same time, with the same database**. The new version may therefore add a column, and
must not remove or rename one that the old version still uses. Do that one version later. When a change does not allow this,
plan a short stop: stop all servers, update one, wait until it has changed the database, then update the others.

What users can still notice: an open WebSocket is closed and has to connect again, and a `POST` in the second in which a
server stops can fail. Applications that finish their open requests after a stop signal make this rare.

**It worked when** the loop of step 4 shows nothing but 200 during a whole rollout.

## 6 Jobs that must run once

A `SCHEDULE` on every server runs on every server: two reports, two invoices. Two ways:

- **Install the job on one server only.** Simple, and right for most. Write down which one it is, and let monitoring complain
  when the job does not report: if this server is lost, somebody has to install the job on another.
- **Let the database decide.** The job runs everywhere, and the first thing it does is to write a row with its name and the
  **planned** time of this run, such as `2026-12-25 03:00`, in a table where this pair may exist only once. The moment in which it really
  starts differs by some milliseconds on each server, and would let all of them through. The one that succeeds works, the others end. This also needs
  the same time zone on all servers.

Jobs that only clean up can run everywhere: what another server has deleted is gone.

A backup of the database is one job for all servers. It belongs next to the database.

On Kubernetes, a `CronJob` belongs to the cluster and starts once, however many pods the application has. In rare cases it can
start twice, so a job should do no harm when it does.

## 7 Add or replace a server

1. Set it up as in step 3, with the version that runs now.
2. Ask it from the load balancer with the `curl` of step 3.
3. Add its line to `haproxy.cfg`, and `sudo systemctl reload haproxy`. Open connections stay. With another load balancer, add it to the
   list of its servers, often called target group or backend pool.
4. Add it to the call of `rollout.sh`, to monitoring and to the collection of logs.

To take one out: remove it from the load balancer first. Stop it when its open requests have ended, for example after a minute. An
open WebSocket is closed then, and has to connect again.

**Logs and monitoring.** Every server only knows its own requests. Collect the logs of all of them in one place, with the name of
the server in each line. Watch the public address **and** each server: when one of two is down, users notice nothing, and you have
to know it before the second one fails.

**It worked when** you have set up a server again from nothing, and know how long it takes.

## 8 Before the first users

The lists in the guides for one server, and these:

| Done when | Proof |
|---|---|
| A user stays logged in | Log in, stop the server that answered, go on working |
| A server can fail | The loop of step 4, and switch one server off instead of stopping the service |
| The others can carry the load | Load test with one server less |
| An update is not noticed | The loop during `rollout.sh` |
| A broken version stops at the first server | `rollout.sh` with a version that does not start, in staging |
| A job runs once | Its log on all servers |
| Nobody gets past the load balancer | `curl` to a server from another computer: no answer |
| Somebody hears about a server that is down | Stop one and wait for the message |

## What this guide does not decide for you

- **The database.** With one database server, that is what fails next. A second copy that takes over by itself is a product or a
  service of its own.
- **Two load balancers**, when you run your own.
- **Two locations.** Servers in one room fail together. Clouds have several zones in one region: spread the servers over them.
- **The number of servers.** It is one more than the load needs, so at least two.

What was tested: [`tests/reverse-proxy.sh`](../../tests/reverse-proxy.sh) puts HAProxy 2.8 and 3.4 in front of two servers with
nginx, and stops one after the other while a client asks without a pause. `tests/rollout.sh` tests the order and what happens
after a failure. Not tested: cloud load balancers, keepalived, IIS behind HAProxy.
