# Which way to run it

![Questions that lead to a type. With an image: docker, or compose for several containers. Without one: program, a native Windows service, or iis. With several servers: Kubernetes or a load balancer](diagrams/choosing.png)

## The short answer

| You have | Take |
|---|---|
| One program on a server | `TYPE=program` |
| One container | `TYPE=docker` |
| A web application on a Windows server with IIS | [`TYPE=iis`](deploy/iis.md) |
| Containers that belong together | `TYPE=compose` |
| Something that runs at night | any program or container, with `SCHEDULE` |
| Several servers, updates without a gap | a program, a container or a Compose project on each server, [behind a load balancer](production/several-servers.md) |
| Many applications on many servers, and a team for them | the [Helm chart](kubernetes.md) on Kubernetes |

Stay with the simplest one that works. Kubernetes on a single server adds a system that needs care of its own, and
nothing gets more reliable: when the server is down, everything is down.

When you have decided, [Deploy your first app](first-app.md) has one page for each way, and the [production guides](production/README.md) lead from an empty server or cluster to an application
that people can rely on.

## When you do not need this toolkit

- **You do not want a `service.conf`.** The guides step by step use single files and small scripts:
  [Linux](by-hand/linux.md), [Docker](by-hand/docker.md), [HTTPS](by-hand/https.md), [IIS](by-hand/iis.md),
  [Windows service](by-hand/windows-service.md).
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
