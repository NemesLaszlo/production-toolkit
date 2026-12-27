# Production in depth

**Did you deploy step by step?** Then you do not need these guides to be ready for your users: go on with [Go live on Linux](../by-hand/go-live-linux.md),
[Go live on Windows](../by-hand/go-live-windows.md), or the steps 8 to 10 of [Deploy to Kubernetes](../by-hand/kubernetes.md#8-get-a-message-when-something-is-down).
What you find here goes further: updates from a pipeline, an application with its database, several servers, and the network of a company. The guides for one server
use a `service.conf`.

Guides that lead from an empty server or cluster to an application that people can rely on. Follow one from top to bottom. Each step says **why** it is there, **what** to do, and **how to see** that it worked.

[![Seven steps: a safe server, it runs, HTTPS, backup, monitoring, updates, go live](../diagrams/walkthrough.png)](#which-one)

## Which one

| You have | Guide | A gap at an update | When the server is lost |
|---|---|---|---|
| A program on Linux | [Linux](linux.md) | Seconds | Restore on a new server |
| A program or a Windows service | [Windows Server](windows.md) | Seconds | Restore on a new server |
| Containers, with or without a database | [Docker](docker.md) | Seconds | Restore on a new server |
| Two to five of these servers, Linux or Windows | First the guide for one, then [Several servers](several-servers.md) | None, only open WebSockets connect again | The other servers go on |
| Many applications, a team for the platform | [Kubernetes](kubernetes.md) | None | The other nodes go on |

Then, in a company, [In a company](company.md): what to ask other teams for, the list for the firewall, a proxy, certificates of your own
authority, servers without internet, findings of scanners, changing passwords, and who does what in which month.

Not sure? [Which way to run it](../choosing.md) helps to decide. Begin with the simplest one that fits: a server that
everybody understands is better than a cluster that one person understands.

## What you have at the end

| | How |
|---|---|
| Few rights | No root, no administrator, a read-only file system. [Every setting, and why](../hardening.md) |
| One way in | HTTPS through a proxy or a Gateway. Everything else is closed |
| No passwords in the open | Files that only the application can read, or a vault, or no password at all |
| Updates without fear | Checks first, and the old version comes back by itself |
| A backup that works | Encrypted, in another place, and restored once as a test |
| Somebody notices | A check from outside, and an alert that has reached a person once |
| Proof | A list for the day before you go live, with a command for each line |

## What they do not promise

"Production-ready" is a property of a whole: application, server, people, habits. The guides cover the part that is the same
almost everywhere, and each one ends with a list of what is still yours to decide, such as compliance, a second location,
or who is called at night. If your company has rules for these, they come first.

What the automatic tests cover: the installers, the examples with their backup and restore, the proxies, the chart and the
network rules in a cluster. What they cannot cover needs a public name, a domain or a cloud. The end of each guide says what
that is.
