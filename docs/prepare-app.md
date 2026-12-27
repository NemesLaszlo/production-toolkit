# Prepare your application

On your own computer, you start the application, you look at it, and you stop it. On a server, programs do this for you: they start it after a
restart of the server, ask whether it works, and stop it for an update. This page shows the six things that your application needs for that.
Each one takes a few lines of code, and your framework may have some of them already.

Do this once, before the first deployment. It is the same for Linux, Windows, Docker and Kubernetes.

![Your application in the middle, with six numbers. 1: it says whether it works, when the update and the monitoring ask. 2: it reads its settings and passwords from outside. 3: it listens where you tell it to, and users come through a proxy. 4: it writes its messages to the screen, and they arrive in the log. 5: it keeps its data in one folder, which the backup copies. 6: it finishes its work and stops, when systemd, Docker or Kubernetes tells it to](diagrams/app-and-server.png)

The numbers in the picture are the numbers of the steps on this page:

| | Your application | Without it |
|---|---|---|
| 1 | Has an address that says whether it works | A broken version stays online, because nobody notices |
| 2 | Reads its settings and passwords from outside | You need another build for each server, and passwords end up in Git |
| 3 | Listens where you tell it to | Strangers can go around HTTPS, or nobody reaches it at all |
| 4 | Writes its messages to the screen, not into a file | The log is lost, or fills the disk |
| 5 | Keeps its data in one folder | An update deletes the files of your users |
| 6 | Finishes its work when it is told to stop | Every update cuts off somebody in the middle of their work |

Each step below begins with a plain explanation. **In detail** then has the exact values and commands, for when you want to know more, or have to repair
something. You can skip these parts at first. At the end is [a complete example](#a-complete-example) for Node.js, Python, .NET and Java.

## 1 An address that says whether it works

This is called a **health check**. It is an ordinary address of your application, usually `/health`. It is not a page for people. A program
opens it and looks only at the number that every answer on the web has, the status code:

| The answer | Means |
|---|---|
| `200` | "I work" |
| `503`, or no answer at all | "I do not work at the moment" |

To begin with, this is one line of code:

| | Add this line |
|---|---|
| Node.js with Express | `app.get('/health', (request, response) => response.send('ok'));` |
| ASP.NET Core | `app.MapGet("/health", () => "ok").AllowAnonymous();` |

Start your application, and open the address in the browser, such as `http://localhost:8080/health`. You see `ok`. **This is enough for the first
deployment.** The rest of this step is for later, when you want to know more than "it runs".

**Why is it not enough that the program runs?** Because a program can run and still be of no use. It may still be starting, or the password of
the database is wrong and every page shows an error. From outside, only a question and an answer show that.

![Two questions to your application. An update, your monitoring and Kubernetes ask /health/ready: can you work for a user now? It answers 200 with the database, and 503 without. Kubernetes and Docker ask /health: do you run? It answers 200 as soon as the program runs. Without a good answer, an update starts the old version again, the monitoring sends you a message, Kubernetes sends no users to a copy that is not ready and starts one again that does not run, and Docker marks the container as unhealthy](diagrams/health-check.png)

### Start with one address, then add a second

Sooner or later, one question becomes two:

| Address | The question | What it looks at | Who should ask it |
|---|---|---|---|
| `/health` | Are you alive? | Nothing else. It only answers | Whatever **starts the application again** when no answer comes, such as Kubernetes |
| `/health/ready` | Can you work for a user now? | Also what the application cannot work without, mostly the database | The update, and your monitoring |

Why two? Imagine that the database is away for a minute. With one address that also asks the database, Kubernetes would start all copies of your
application again. That does not repair the database, and everybody waits even longer. With two, the copies stay, and work again as soon as the
database is back.

The guides write `/health` in every command. When you have both addresses, write `/health/ready` for the update and for the monitoring. One exception:
with Docker, the update asks the `HEALTHCHECK` that is written in the Dockerfile, which is `/health`.

### Rules for these addresses

- **No sign-in.** The programs that ask have no user. If your application sends them to its sign-in page, that page counts as an answer, and the
  check says "it works" when it does not.
- **Say nothing else.** `ok` is enough. No versions, no server names and no error texts: everybody on the internet can open it.
- **Answer fast**, within a second or two. An answer that takes longer than some seconds counts as none.
- **Do not ask services that you can work without**, such as a mail server. Otherwise, their failure becomes yours.

An application without a page for this, for example one that you bought? Take an address that answers without a sign-in, such as `/`. It is
better than nothing.

### In detail: who asks, how often, and what counts as an answer

| Who asks | How | A good answer | When there is none |
|---|---|---|---|
| `update.sh`, step by step | `curl --fail`, every second for up to 60 seconds. One answer may take 5 seconds | A status below 400. It does not follow a redirect, so a `302` to a sign-in page counts as good | The link `current` points to the old version again, and the service restarts. Exit code 1 |
| `install` and `update` with `service.conf` | The same with `HEALTH_URL`, for `HEALTH_TIMEOUT` seconds (60). It follows redirects | A status below 400 at the end | The version from before comes back. Exit code 1 |
| Docker, with the Dockerfiles in [`docker/`](../docker) | `HEALTHCHECK`, every 30 seconds. One answer may take 5 seconds. During the start it asks every 2 seconds, for up to 60 seconds (Java: 90) | `200` | After 3 failures in a row, the state is `unhealthy`. Docker alone does **not** restart the container. An update looks at this state, and goes back |
| Kubernetes, `readinessPath` | Every 10 seconds. One answer may take 3 seconds | A status from 200 to 399 | After 3 failures, this pod gets no requests until it answers again. An update does not go on before the new pod is ready |
| Kubernetes, `livenessPath` | The same. Until the first good answer, a startup probe asks it every 2 seconds, for up to 120 seconds (`startupSeconds`) | A status from 200 to 399 | After 3 failures, the container is restarted |

These commands show what the others see:

```bash
curl -s -o /dev/null -w '%{http_code} in %{time_total}s\n' http://127.0.0.1:8080/health/ready
docker inspect -f '{{json .State.Health}}' CONTAINER       # the last five answers
kubectl describe pod -n my-app                             # "Readiness probe failed: ..." is at the end
```

Give the check of the database a time limit that is shorter than the one of whoever asks. In the examples it is 2 seconds, because Kubernetes waits
for 3. And let it use the connections that your application has open already, as in the example for Node.js. A new connection for each question is
slower.

## 2 Settings and passwords come from outside

The same build should run on your computer, on a test server and in production. What is different there does not belong into the code: the
address of the database, passwords, the port.

The usual way is an **environment variable**. This is a value with a name that the system gives to a program when it starts it. On your computer
you write it in front of the command, as in `PORT=8080 node server.js`. On a server, you write it into a file that only the administrator can read, and
the guides show where.

- Every setting has a name, such as `DATABASE_URL`. Write the names down in the README of your application, without the values of the passwords.
- When an important one is missing, end with a message that names it. Otherwise, you search for the reason in the middle of the night.
- A password never goes into Git, also not into a private repository. If one is there already, change it: deleting the file does not remove it from
  the history.

### In detail: where the variables come from, and who can see them

| It runs with | Settings | Passwords |
|---|---|---|
| systemd, step by step | `Environment=` in the service file. Every user of the server can read it with `systemctl cat` | `EnvironmentFile=/opt/my-app/my-app.env`, which only root can read (mode 600). systemd reads it before it starts your program as its own user |
| `service.conf` | `ENV=`. It is copied into the service file, so every user can read it as well | The file in `ENV_FILE=` |
| Docker Compose | `environment:` in `compose.yaml` | The file in `env_file:`. Whoever may use Docker can see the values with `docker inspect`. They could also become root, so give this right to few people |
| Kubernetes | `env:` in `values.yaml` | A Secret, named in `envFromSecrets`. Whoever may read Secrets in this namespace can read it |
| IIS | The settings of the application pool. Only administrators can read them | The same place |
| A Windows service | The registry. Every user of the server can read it | A file `secrets.json`, which only administrators and the account of the service can read |
| A task on Windows, step by step | `settings.env` | The same file. Only administrators and the account of the task can read it |

On a Linux server, the variables of a running program are in `/proc/PID/environ`. Only root and the user of the program can open it. This is one more
reason for [a user of its own for each application](security.md#one-user-for-each-application).

Stricter than a variable is a file for each password. ASP.NET Core reads a folder with such files with `AddKeyPerFile`, and Spring Boot with
`spring.config.import=configtree:/run/secrets/`.

**The exit code 78** in the examples comes from an old list, `sysexits.h`, where it means "the configuration is wrong". On Linux, the service then
stays down, and does not try the same mistake again every five seconds. Step by step, this is the line `RestartPreventExitStatus=78`, and with a
`service.conf` the key `NO_RESTART_EXIT_CODE`. On Windows, only a `service.conf` knows this number. Docker and Kubernetes do not, and try again.
Spring Boot ends with 1 when a setting is missing.

## 3 It listens where you tell it to

A web application waits for visitors at an address and a port of the computer. The address decides who can come in:

| It listens on | Who reaches it | Use it |
|---|---|---|
| `127.0.0.1` | Only programs on the same computer | For a program directly on a server. nginx, Apache or IIS takes the visitors over HTTPS, and passes them on |
| `0.0.0.0` | Everybody who reaches the computer | In a container. There, `127.0.0.1` would be the inside of the container, and nobody could come in |

So let both come from the settings, with `127.0.0.1` and `8080` as the values when nobody says anything else. The guides use the port 8080
everywhere. A second application on the same server takes another one, such as 8081.

**Tell your application that nginx, Apache or IIS stands in front of it.** Otherwise, all visitors seem to come from `127.0.0.1` and over HTTP, links
begin with `http://`, and a sign-in can end in endless redirects. In Express, this is the line `app.set('trust proxy', 'loopback');`. In ASP.NET Core,
it is the variable `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true` on the server. An ASP.NET Core application that runs in IIS itself needs nothing.
[Other frameworks, and containers](by-hand/https.md#4-tell-your-application)

### In detail: who can reach a port

This shows it on the server. `127.0.0.1:8080` is closed to the outside. `0.0.0.0:8080` and `*:8080` are open:

```bash
sudo ss -ltnp 'sport = :8080'
```

In PowerShell, it is `Get-NetTCPConnection -LocalPort 8080 -State Listen`. Three things surprise many people:

- **Docker goes around the firewall.** A port that you publish as `8080:8080` is open to the network, also when `ufw` says no, because Docker writes
  its own rules. Write `127.0.0.1:8080:8080`. [More about ports](docker.md#ports)
- **In IIS, the address and the port belong to the site**, and not to the application. IIS hands the requests over by itself, and `HOST` and `PORT`
  count for nothing there.
- **Ports below 1024 need extra rights on Linux.** Your application does not need such a port, because the proxy has 80 and 443.

## 4 Messages go to the screen

Write them with `console.log`, `print` or the logger of your framework, and do not write a log file yourself. The program that starts your application
collects them: systemd on Linux, Docker, or Kubernetes. It adds the time. With the settings in our guides, it also deletes old messages, so that they
do not fill the disk. On Windows, this is different for each kind of program, see below. The guides show the command that reads them.

Do not write passwords, tokens or the personal data of your users into the log. Many people can read it.

### In detail: from the screen into the log

"The screen" is the standard output (`stdout`) and the standard error output (`stderr`) of a program. systemd leads both into its journal, and Docker
into the log of the container.

On Windows, it depends on what runs your program:

| It runs as | Where its messages are |
|---|---|
| A program with `service.conf` | The toolkit collects them in files, and deletes the old ones |
| A task, step by step | `start.cmd` writes them into a file, and puts the file aside at the next start. It deletes nothing in between |
| A site in IIS, or a Windows service | Nobody collects the screen. ASP.NET Core writes warnings and errors into the event log by itself. For another program, use a logger that writes there |

- **One line for each event.** The journal and Docker make one entry from each line, so a message with ten lines becomes ten entries. When a tool will
  search in your logs, write each line as JSON.
- **Python keeps its output back** when it does not write to a terminal. After a crash, the last lines are missing. The variable `PYTHONUNBUFFERED=1`
  changes this, and the Dockerfile for Python sets it.
- **A number for each request.** Write it into every line that belongs to this request. When many users are there at the same time, you can still see
  what belongs together.

## 5 Data goes into one folder

Every new version of your application gets a new folder or a new container. What the old one has written next to its own program is then no longer
there. So files that must stay, such as uploads, go into one folder outside of the program, and its place comes from a setting, here `DATA_FOLDER`.

It is also the only folder into which your application may write on the server. Somebody who breaks in cannot change the program itself. And it is
the folder that the backup copies.

Data in a database? Then this folder can stay empty, and the database needs a backup of its own.

## 6 It stops when it is told to

Before an update, the system asks your application to stop. On Linux and in a container, it sends the **signal** `SIGTERM`, and on your own computer
Ctrl+C does nearly the same (`SIGINT`). Windows has other ways for this, which are in the table below. Your application should then:

1. take no new requests,
2. finish those that it is working on,
3. close the database, and end.

![After SIGTERM, a good application takes no new requests, finishes the open ones, closes the database and ends with code 0. One that ignores the signal goes on, and is killed with SIGKILL after 30 seconds, with code 137](diagrams/stop-signal.png)

It has 30 seconds for this in our guides. Docker alone gives it only 10. After that, it is ended by force. The web servers of .NET, Spring Boot and
Uvicorn do this by themselves. In Node.js, you write it yourself, as in the example.

### In detail: from the signal to the end

| It runs with | It sends | It waits | Then |
|---|---|---|---|
| systemd, step by step | `SIGTERM` to all processes of the service | 30 seconds (`TimeoutStopSec`) | `SIGKILL`, which no program can catch |
| `service.conf` | The same | 30 seconds (`STOP_TIMEOUT`). systemd itself waits 15 more, so that a container can end first | `SIGKILL` |
| Docker Compose, step by step | `SIGTERM` to the first process in the container | 30 seconds (`stop_grace_period`). Without this line, it is 10 | `SIGKILL`. The exit code is 137 |
| Kubernetes, with the chart | It waits for 5 seconds (`preStopSeconds`), then sends `SIGTERM` | 30 seconds, and the 5 are part of it | `SIGKILL` |
| IIS | The pool stops, and ASP.NET Core learns it from IIS | 30 seconds (`shutdownTimeLimit`, or `STOP_TIMEOUT` with `service.conf`) | IIS ends the process |
| A Windows service | The stop command of Windows | `by-hand/windows/update.ps1` waits 60 seconds. When the server itself restarts, Windows decides | The process is ended |
| A program on Windows with `service.conf` | Ctrl+C | 30 seconds (`STOP_TIMEOUT`) | The process and its children are ended |
| A task on Windows, step by step | Nothing | 0 seconds | It is ended at once |

- **Why does Kubernetes wait first?** It stops a pod and takes it out of the Service at the same moment, so for a short time new requests still
  arrive. An application that closes at once would answer them with an error. The key for the whole time in `values.yaml` is
  `terminationGracePeriodSeconds`.
- **The first process in a container has to be your application**, because only this one gets the signal. With `CMD npm start`, the first process is a
  shell or npm, and the signal may end there. The Dockerfiles of the toolkit use the form with brackets for this reason:
  `ENTRYPOINT ["node", "server.js"]`. In a script that starts your application, write `exec` in front of the last command.
- **Some work takes longer than 30 seconds.** Put it into [a job](ai/model-calls.md#longer-than-a-few-seconds-a-job) that is stored in the database
  and can start again.
- **.NET and Java may end with the code 143** after an ordinary stop. This is 128 plus 15, the number of `SIGTERM`. The service file in the guide has
  `SuccessExitStatus=143`, so that systemd does not call it a failure.

- **Windows has no `SIGTERM`.** Node.js gets `SIGINT` there, and .NET stops in the same way as on Linux. A task that you set up step by step is ended
  at once, without a question. So a program with requests that must not break off belongs into IIS, into a Windows service, or gets a `service.conf`.

On Linux and macOS, this shows how long your application needs, and with which code it ends:

```bash
node server.js & sleep 2; time { kill -TERM $!; wait $!; echo "exit code $?"; }
```

## A complete example

Each example does all six things. The numbers in the comments are the numbers of the steps above. It needs a PostgreSQL database, so that
you see how `/health/ready` asks for it. Take the lines you need for your own application.

### Node.js

With `npm install express pg`. This is `server.js`:

```js
const express = require('express');
const { Pool } = require('pg');

// 2 Settings from outside, and a clear message when one is missing
const { DATABASE_URL, HOST = '127.0.0.1', PORT = '8080', DATA_FOLDER = './data' } = process.env;
if (!DATABASE_URL) {
  console.error('The setting DATABASE_URL is missing.');
  process.exit(78); // 78 means: the settings are wrong
}

const database = new Pool({ connectionString: DATABASE_URL, connectionTimeoutMillis: 2000 });
database.on('error', (error) => console.error('The database is away:', error.message)); // without this line, the program would end

const app = express();
app.set('trust proxy', 'loopback'); // 3 A proxy on this server says who the visitor is
app.get('/', (request, response) => response.send('Hello'));

// 1 Are you alive?
app.get('/health', (request, response) => response.send('ok'));

// 1 Can you work for a user now?
app.get('/health/ready', async (request, response) => {
  try {
    await database.query('SELECT 1');
    response.send('ok');
  } catch (error) {
    console.error('Not ready:', error.message); // the reason goes to the log, not to the visitor
    response.status(503).send('not ready');
  }
});

// 3 The address and the port come from the settings. 4 The message goes to the screen
const server = app.listen(Number(PORT), HOST, () => console.log(`Listening on ${HOST}:${PORT}, data in ${DATA_FOLDER}`)); // 5

// 6 Finish the requests, close the database, end
function stop() {
  server.close(async () => {
    await database.end();
    console.log('Stopped cleanly');
  });
}
process.on('SIGTERM', stop);
process.on('SIGINT', stop);
```

Start it with `node server.js`, not with `npm start`. Otherwise, the signal to stop reaches npm, and may not reach your application.

### Python

With `pip install fastapi uvicorn "psycopg[binary]"`. This is `main.py`:

```python
import logging
import os
import sys

import psycopg
from fastapi import FastAPI, Response

# 2 Settings from outside, and a clear message when one is missing
DATABASE_URL = os.environ.get("DATABASE_URL")
DATA_FOLDER = os.environ.get("DATA_FOLDER", "./data")  # 5
if not DATABASE_URL:
    print("The setting DATABASE_URL is missing.", file=sys.stderr)
    sys.exit(78)  # 78 means: the settings are wrong

log = logging.getLogger("uvicorn.error")  # 4 The logger of Uvicorn writes to the screen
app = FastAPI()


@app.get("/")
def hello():
    return "Hello"


# 1 Are you alive?
@app.get("/health")
def health():
    return "ok"


# 1 Can you work for a user now?
@app.get("/health/ready")
def ready(response: Response):
    try:
        with psycopg.connect(DATABASE_URL, connect_timeout=2) as database:
            database.execute("SELECT 1")
        return "ok"
    except psycopg.Error as error:
        log.error("Not ready: %s", error)  # the reason goes to the log, not to the visitor
        response.status_code = 503
        return "not ready"
```

The address, the port (3) and the time for stopping (6) are in the command that starts it:

```bash
python -m uvicorn main:app --host 127.0.0.1 --port 8080 --timeout-graceful-shutdown 8
```

### .NET

With `dotnet add package Npgsql`. This is `Program.cs`:

```csharp
using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Npgsql;

var builder = WebApplication.CreateBuilder(args);

// 2 Settings from outside. The variable is called ConnectionStrings__Default, with two underscores
var connection = builder.Configuration.GetConnectionString("Default");
if (string.IsNullOrEmpty(connection))
{
    Console.Error.WriteLine("The setting ConnectionStrings__Default is missing.");
    return 78; // 78 means: the settings are wrong
}
var dataFolder = builder.Configuration["DATA_FOLDER"] ?? "./data"; // 5

builder.Services.AddSingleton(NpgsqlDataSource.Create(connection));

// 1 What the application cannot work without. With Entity Framework: .AddDbContextCheck<MyDbContext>(tags: ["ready"])
builder.Services.AddHealthChecks().AddCheck<DatabaseCheck>("database", tags: ["ready"], timeout: TimeSpan.FromSeconds(2));

var app = builder.Build();
app.MapGet("/", () => "Hello");

// 1 Are you alive? It asks nothing else
app.MapHealthChecks("/health", new HealthCheckOptions { Predicate = _ => false });

// 1 Can you work for a user now? It answers 503 when the database does not
app.MapHealthChecks("/health/ready", new HealthCheckOptions { Predicate = check => check.Tags.Contains("ready") });

app.Logger.LogInformation("The data is in {Folder}", dataFolder); // 4 To the screen
app.Run(); // 6 It stops cleanly by itself
return 0;

class DatabaseCheck(NpgsqlDataSource database) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancel = default)
    {
        await using var command = database.CreateCommand("SELECT 1");
        await command.ExecuteScalarAsync(cancel);
        return HealthCheckResult.Healthy(); // an error above counts as "not healthy"
    }
}
```

The address and the port (3) come from the variable `ASPNETCORE_URLS`, for example `http://127.0.0.1:8080`. Behind a proxy, set also
`ASPNETCORE_FORWARDEDHEADERS_ENABLED=true`.

### Java with Spring Boot

Spring Boot has all of this. Add the package `spring-boot-starter-actuator`, and write this into `application.properties`:

```properties
# 2 and 3: from the variables HOST, PORT and DATABASE_URL. For Java, the last one looks like jdbc:postgresql://server/database
server.address=${HOST:127.0.0.1}
server.port=${PORT:8080}
spring.datasource.url=${DATABASE_URL}
# 5
app.data-folder=${DATA_FOLDER:./data}
# 1: two addresses, and the second one also asks the database
management.endpoint.health.probes.enabled=true
management.endpoint.health.group.readiness.include=readinessState,db
# 6: finish the requests that are running
server.shutdown=graceful
spring.lifecycle.timeout-per-shutdown-phase=20s
```

The addresses have other names here: `/actuator/health/liveness` in the place of `/health`, and `/actuator/health/readiness` in the place of
`/health/ready`. Use them in the commands of the guides.

## Try it on your computer

Before you go to a server, look at all of it once. In a terminal, start your application with its settings. This is the example for Node.js:

```bash
DATABASE_URL=postgres://user:password@localhost:5432/mydb PORT=8080 node server.js
```

In PowerShell, each setting is a line of its own. This is the example for .NET. `--no-launch-profile` is important: without it, `dotnet run` takes the
address from the file `launchSettings.json` of your project, and not from your setting:

```powershell
$env:ConnectionStrings__Default = 'Host=localhost;Username=user;Password=password;Database=mydb'
$env:ASPNETCORE_URLS = 'http://127.0.0.1:8080'
dotnet run --no-launch-profile
```

Then, in a second terminal:

```bash
curl -i http://127.0.0.1:8080/health             # on Windows: curl.exe
curl -i http://127.0.0.1:8080/health/ready
```

- [ ] Both answers begin with `HTTP/1.1 200`.
- [ ] Stop the database. `/health` still says `200`, and `/health/ready` says `503`.
- [ ] Start the database again. `/health/ready` says `200`, without a restart of your application.
- [ ] Start it without the address of the database. It ends, and names the missing setting.
- [ ] Press Ctrl+C. It ends within some seconds, by itself.

Does your application run as several copies, in Kubernetes or on several servers? Then two more things matter. A user may reach another copy
with every click, so sign-ins and uploads must not be only in the memory or on the disk of one copy. And a job that runs every night would run in every
copy, so it needs [a place of its own](scheduled-jobs.md).

## Next

Your application is ready for a server. [Deploy your first app](first-app.md) helps you to choose where it runs, and leads you to the right guide.

The tests of this repository take the examples for Node.js, Python and .NET from this page, and run them with a real database. The one for Spring
Boot follows its documentation, and was not run.
