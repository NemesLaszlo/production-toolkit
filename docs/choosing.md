# Which way to run it

![Where should it run? On a Linux server: Deploy with Docker when you like containers or have no preference, and Deploy on Linux when it should run without Docker. On a Windows server: Deploy to IIS for ASP.NET Core or a site made of files, and Deploy on Windows for Node.js, Java, Python and all others. In a Kubernetes cluster of your company: Deploy to Kubernetes, with an image that a registry stores](diagrams/choose-server.png)

## The short answer

| You have | Take | Step by step | With one command |
|---|---|---|---|
| One application, and no preference | Docker on one Linux server | [Deploy with Docker](by-hand/docker.md) | [Docker image](deploy/docker-image.md) |
| A program that should run without Docker | A Linux service | [Deploy on Linux](by-hand/linux.md) | [Linux service](deploy/linux-service.md) |
| An application and its database, both in containers | Docker Compose on one Linux server | [Deploy with Docker](by-hand/docker.md) | [Production with Docker](production/docker.md) |
| An ASP.NET Core application or a site made of files, and a Windows server | A site in IIS | [Deploy to IIS](by-hand/iis.md) | [Windows with IIS](deploy/iis.md) |
| Any other program, also Node.js, Java and Python, and a Windows server | A Windows service or a task | [Deploy on Windows](by-hand/windows-service.md) | [Windows service](deploy/windows-service.md) |
| Something that runs at night and then ends | A job, which a timer starts | | [Scheduled jobs](scheduled-jobs.md) |
| An application that has to stay available during an update, or when a server fails | Two or more servers behind a load balancer, which spreads the requests | | [Several servers](production/several-servers.md) |
| Many applications, and a team that looks after a cluster | Kubernetes | [Deploy to Kubernetes](by-hand/kubernetes.md) | [Kubernetes](deploy/kubernetes.md) |

Stay with the simplest one that works. Kubernetes on a single server adds a system that needs care of its own, and
nothing gets more reliable: when the server is down, everything is down.

**Then:** [prepare your application](prepare-app.md), open the page in your row, and follow it from top to bottom. For the first application, go
step by step. [What the two ways are](first-app.md#1-where-should-it-run-and-how-do-you-want-to-work)

### The same in service.conf

With one command, the line `TYPE` in [`service.conf`](configuration.md) says what runs:

![Questions that lead to a type. With an image: docker, or compose for several containers. Without one: program, a native Windows service, or iis. With several servers: Kubernetes or a load balancer](diagrams/choosing.png)

| `TYPE` | What runs |
|---|---|
| `program` | One program: under systemd on Linux, under Task Scheduler or as a Windows service on Windows |
| `docker` | One container |
| `compose` | Several containers that belong together, from a Compose file |
| `iis` | A web application in IIS, on Windows only |

A line `SCHEDULE` turns a program or a container into a job. Kubernetes has no `service.conf`. There, the file is called `values.yaml`.

## When you do not need this toolkit

- **Containers only, Linux, and you are happy with Docker.** `docker run --restart unless-stopped`, or `restart:
  unless-stopped` in Compose, brings them back after a crash and a reboot. The toolkit adds checks before an update, the
  way back to the old version, one log and one way to work for programs, containers and jobs.
- **Podman.** [Quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html) builds systemd units from
  a similar file and is part of Podman.
- **Dozens of servers.** Ansible, or whatever manages them already, should write the units.
- **A Windows program that must appear in the Services console**, but was not written as a service.
  [WinSW](https://github.com/winsw/winsw) wraps it. The toolkit uses a scheduled task instead, so that no additional
  program has to be downloaded, trusted and updated.

## Program or container?

| | Program | Container |
|---|---|---|
| What has to be on the server | The runtime, such as Python or Java, in the right version | Docker |
| Rights | An account with few rights, in a sandbox | Whoever controls Docker controls the server |
| Going back | Keep the old folder | Name the old image tag |
| Hardware, USB, GPU | Direct | Needs options |
| On Windows Server | Works everywhere | Windows containers, whose images must match the version of Windows. Docker Desktop is [not supported on Windows Server](https://docs.docker.com/desktop/setup/install/windows-install/) |

A single self-contained binary gains little from a container. An application with a runtime, native libraries and helper
programs gains a lot.
