# Hardening: every setting, and why

Every application can have a vulnerability. The settings on this page limit the damage when one is exploited: each of them
removes a right that the application does not need, and that an attacker could use. The [security page](security.md) has the larger picture:
accounts, secrets, the server around the application.

![Five layers of protection: firewall, reverse proxy or Gateway, account with few rights, sandbox or container, and the application, with what each one does](diagrams/security.png)

## The list

| | Linux program | Windows program | Docker and Compose | Kubernetes |
|---|---|---|---|---|
| Does not run as root or administrator | On | On | You choose the image, the installer tells you | On, root is refused |
| An account of its own | On | Native services: on. Tasks: name one with `ACCOUNT` | The user of the image | Service account without rights |
| No special rights of root (capabilities) | On | | `--cap-drop=ALL`, in all examples | On |
| Cannot get more rights later | On | | On | On |
| Cannot change its own program and settings | On | On | `--read-only`, in all examples | On |
| Writes only where it has to | `WRITABLE_PATH` | `WRITABLE_PATH` | `VOLUME`, `--tmpfs` | `writablePaths`, `persistence` |
| Filter for system calls | On | | On, from Docker | On |
| Limit for memory | You set it | | `--memory`, in all examples | On, adapt it |
| Limit for processes | On, from systemd | | `--pids-limit`, in all examples | From the cluster |
| Not reachable from the network | Your application, `127.0.0.1` | Your application, `127.0.0.1` | `PORT=127.0.0.1:...` | `networkPolicy` |
| Secrets not visible to other users | `ENV_FILE`, the installer checks it | `ENV_FILE`, the installer checks it | Files, see `examples/production` | Secrets, never in the chart |
| Fixed versions | | | `IMAGE` with a version | A missing or `latest` tag is refused |
| HTTPS, TLS 1.2 and 1.3 only | Reverse proxy | Reverse proxy (IIS) | Reverse proxy | Gateway |
| Other sites cannot show it in a frame | Reverse proxy | Reverse proxy (IIS) | Reverse proxy | Your application |

"On" means that you get it without writing anything. An empty field means that the platform has nothing for it here.

`sudo ./toolkit.sh audit my-app`, on Windows `.\toolkit.ps1 audit my-app`, checks an installed service against this list, and says how to repair what it
finds. For an image, [`docker/check.sh`](../docker/check.sh) does it before it reaches a server.

## Programs on Linux

The installer writes these into the systemd unit. `HARDENING=no` in `service.conf` leaves out everything from
`NoNewPrivileges` on. Better: keep it, and loosen the one setting that is in the way.

| Setting in the unit | What it does, and why | When it is in the way |
|---|---|---|
| `User=<name>` | A system account of its own, without a login. The damage stays with this application | `ACCOUNT` names another one |
| The folder of the application, `root:<name>` with the mode `750` | Only root and this account can open it, so other users and other applications cannot read the program and the files next to it. The unit is not in this folder, and everybody can read it, with the values of `ENV`, `ARGUMENT` and `COMMAND`: passwords belong into `ENV_FILE`. The folder belongs to root, because the owner of a file can always change it: the program must not be able to replace itself. The first installation closes the folder. An update leaves it as it is, and `audit` tells you when it is open | Another program needs files in there, such as nginx: put those into a folder of their own |
| `UMask=0027` | New files cannot be read by other users | |
| `NoNewPrivileges` | `sudo` and other setuid programs give no rights. This closes the usual way from a small account to root | Programs that call `sudo` |
| `CapabilityBoundingSet=` (empty) | None of the special rights of root, not even for a process that becomes root | `ALLOW_LOW_PORTS=yes` keeps the one for ports below 1024 |
| `ProtectSystem=strict` | The whole file system is read-only, except for `/var/lib/<name>` and each `WRITABLE_PATH`. Nobody can leave a program behind that starts again tomorrow | "Read-only file system": add a `WRITABLE_PATH` |
| `ProtectHome=read-only` | No changes in home folders, for example to SSH keys | |
| `PrivateTmp` | A `/tmp` of its own. Files of other programs there are not visible, and traps in it do not work | Programs that exchange files through `/tmp` |
| `PrivateDevices` | No disks, no other hardware, only things like `/dev/null` | Serial ports, graphics cards |
| `ProtectProc=invisible` | Processes of other users are hidden, and with them their command lines | Monitoring programs |
| `ProtectKernelTunables`, `ProtectKernelModules`, `ProtectKernelLogs`, `ProtectControlGroups` | The kernel cannot be changed, extended or read out | |
| `ProtectClock`, `ProtectHostname` | Time and host name stay. Certificates and logs depend on them | |
| `RestrictNamespaces` | No containers inside of the service. Many attacks on the kernel begin with one | Chromium and other browsers |
| `RestrictAddressFamilies` | Only IP, local sockets and the query of network settings. Rare protocols had many mistakes in the kernel | Bluetooth, raw packets |
| `RestrictSUIDSGID` | It cannot create programs that run with the rights of another user | |
| `RestrictRealtime` | It cannot take the processor for itself | Audio, control of machines |
| `RemoveIPC` | Shared memory is removed at the stop | Not set with `ACCOUNT`, because others may use the same account |
| `LockPersonality`, `SystemCallArchitectures=native` | No old or foreign ways into the kernel | 32-bit programs |
| `SystemCallFilter=@system-service` | Only the calls to the kernel that services use. Others, such as mounting a disk or restarting the computer, are answered with "Operation not permitted" | Debuggers, programs that mount |

To loosen one setting, `sudo systemctl edit my-app`. The installer does not overwrite this file:

```ini
[Service]
RestrictNamespaces=no
```

Two settings are missing on purpose. `MemoryDenyWriteExecute` stops .NET, Java and Node.js, which create program code
while they run. `ProcSubset=pid` hides the size of the memory from runtimes that adapt to it.

A limit for memory needs a number that only you know. With `sudo systemctl edit my-app`:

```ini
[Service]
MemoryMax=1G
```

**See for yourself.** systemd rates every service from 0, no rights, to 10. The first line should be below 3. The
second shows the account, the third should show only zeros:

```bash
systemd-analyze security my-app | tail -1
ps -o user=,args= -p "$(systemctl show -p MainPID --value my-app)"
grep CapEff "/proc/$(systemctl show -p MainPID --value my-app)/status"
```

And this one should say `root my-app 750`: `stat -c '%U %G %a' /opt/my-app`

`ACCOUNT=root` keeps the sandbox but not the account and the empty list of capabilities. It is meant for jobs that must
read the files of everybody, such as `examples/files-backup`.

## Programs on Windows

Windows has no counterpart to the sandbox of systemd for ordinary programs. The account carries most of the weight, so
choose it with care.

| What | How it is set up, and why |
|---|---|
| A local account for each task | In no group, with a random password that nobody sees, and one more right: "Log on as a batch job". So no application can read the files of another one. With `service.conf`, the installer creates it, and `uninstall` removes it. Step by step, [`new-account.ps1`](../by-hand/windows/new-account.ps1) does |
| Not `LOCAL SERVICE` | Windows has it for services with few rights, but all programs with it are one and the same account, and can read each other's files. `ACCOUNT=LOCAL SERVICE` still works. [Other accounts](windows.md#accounts) |
| `NT SERVICE\<name>` for a native service | An account of its own, without a password that somebody could learn |
| Only reading in the folder of the application | The installer grants reading there and writing in each `WRITABLE_PATH`, nothing else |
| The folder of the application is closed for other users | Only administrators, Windows itself and the account of the service can open it. With `service.conf`, the first installation does this. For an installed service, `audit` prints the command |
| `C:\Program Files\production-toolkit\<name>` | The settings, and the script that runs the program. Only administrators can change them, because whoever can decides what runs |
| Folders that others can change are refused | A new folder below `C:\` lets every user write. Installing from there would give each of them the service |
| Links are refused | The service can write to its data folder and could replace it by a link to another place. The installer does not follow it |
| `ENV_FILE` | The installer tells you when others can read it, and prints the command that changes it |

**See for yourself**, in PowerShell as administrator:

```powershell
Get-CimInstance Win32_Process -Filter "Name='my-app.exe'" | Invoke-CimMethod -MethodName GetOwner | Select-Object Domain, User
icacls 'C:\Program Files\my-app'
```

The task of a container or a Compose project runs as `SYSTEM`, because only administrators may use the Docker engine.
The container does not get these rights.

## Applications in IIS

`TYPE=iis` sets these up. [Windows with IIS](deploy/iis.md) shows the way there.

| What | How it is set up, and why |
|---|---|
| A pool of its own, with the identity `IIS AppPool\<name>` | An account that nothing else uses, without a password. The damage stays with this application |
| Anonymous visitors count as this account | The default, `IUSR`, is shared by all sites of the server |
| Reading in `SITE_FOLDER`, writing only in each `WRITABLE_PATH` | A page that somebody uploads cannot become a part of the application, because the data is not in the folder that IIS serves |
| The folder is closed for other users | Other pools of this server have accounts of their own, and cannot read the program or the data. A site made only of files stays open |
| `ENV` and `ENV_FILE` in the pool | They are in `applicationHost.config` and in the folder of the service, which only administrators can read. No password is in `web.config` |
| TLS 1.2 and 1.3 for this name, whatever the rest of the server allows | Old versions can be broken |
| `http://` leads to `https://`, with `Strict-Transport-Security` for five minutes | Short, so that a mistake with the certificate locks nobody out. When HTTPS has worked for some days, let your application send a longer one |
| A site or a pool of somebody else is refused | The same name, or the same host name, would take over the visitors of another site |

**See for yourself**, in PowerShell as administrator. The first command shows the account, the second its rights:

```powershell
Get-CimInstance Win32_Process -Filter "Name='w3wp.exe'" | Invoke-CimMethod -MethodName GetOwner | Select-Object Domain, User
icacls 'C:\Program Files\my-app\releases\1.0.0'
```

## Containers

The toolkit adds `no-new-privileges` and a log with a limit to every container of `TYPE=docker`. (Not `no-new-privileges` with
Docker from the snap package, which cannot start containers with it.) The rest depends on the image, so
it is in your file. These lines are in [`examples/docker`](../examples/docker/service.conf), and in
[`examples/production`](../examples/production/compose.yaml) as Compose:

| `service.conf` | Compose | Why |
|---|---|---|
| An image that does not run as root, or `DOCKER_OPTION=--user=1000:1000` | `user: "1000:1000"` | Root in a container is root on the server as soon as there is a way out of the container. The installer prints a note for an image that starts as root and keeps its capabilities |
| `DOCKER_OPTION=--cap-drop=ALL` | `cap_drop: [ALL]` | Docker leaves a container 14 special rights of root. An application behind a proxy needs none |
| Added by the toolkit | `security_opt: ["no-new-privileges:true"]` | A setuid program in the image gives no rights |
| `DOCKER_OPTION=--read-only` and `--tmpfs=/tmp` | `read_only: true`, `tmpfs: [/tmp]` | Nobody can change the program or leave one behind |
| `DOCKER_OPTION=--memory=512m` | `mem_limit: 512m` | Without a limit, one container takes the memory of the whole server |
| `DOCKER_OPTION=--pids-limit=200` | `pids_limit: 200` | The same for processes |
| Added by the toolkit | `logging: { driver: local }` | The default never deletes a log and fills the disk |
| `PORT=127.0.0.1:8080:8080` | `ports: ["127.0.0.1:8080:8080"]` | Docker opens other ports past ufw |
| | `networks:` with `internal: true` | The database has no way to the internet, and nobody there has a way to it |
| | `secrets:` | A file is not visible in `docker inspect`, a variable is |

**Databases work this way too.** In `examples/production`, PostgreSQL runs without root, without capabilities and with a
read-only file system. Most images start as root only to give the data folder to their own user. A new volume already
belongs to that user, because the image has the folder, so the step is not needed. A volume that an older version filled as root needs it once:
`docker run --rm -v my-data:/data alpine chown -R 70:70 /data`.

**Some jobs need root.** A backup must read files of several users. The examples then drop all capabilities and give
one back: `DAC_READ_SEARCH` to read everything, or `DAC_OVERRIDE` to write as well.

**When something fails:**

| Message | Change |
|---|---|
| "Read-only file system" | Add the folder: `--tmpfs=/run` when it may be lost, a `VOLUME` when not |
| "Permission denied" on a port | Listen above 1024 in the container, and publish that port |
| "Permission denied" on a volume | The volume belongs to another user, see [Docker](docker.md#the-container-is-disposable) |
| "Operation not permitted" at the start | The image changes its user itself. Name the user with `--user`, or give back `--cap-add=SETUID` and `--cap-add=SETGID`, and `--cap-add=CHOWN` when it also changes the owner of files |

**See for yourself:**

```bash
docker exec my-app id                                # not uid=0
docker exec my-app cat /proc/1/status | grep Cap     # CapEff only zeros
docker exec my-app touch /test                       # Read-only file system
docker port my-app                                   # only 127.0.0.1
```

## Kubernetes

The chart meets the "restricted" Pod Security Standard, the strictest one of Kubernetes, without any change. The values:

| `values.yaml` | Why |
|---|---|
| `podSecurityContext.runAsNonRoot: true` | Kubernetes does not start an image that runs as root |
| `podSecurityContext.seccompProfile: RuntimeDefault` | The filter for system calls. Without this line, Kubernetes has none |
| `containerSecurityContext.allowPrivilegeEscalation: false` | The same as `no-new-privileges` |
| `containerSecurityContext.readOnlyRootFilesystem: true` | The program cannot be changed. `writablePaths` lists the exceptions, each with a limit of its size |
| `containerSecurityContext.capabilities.drop: [ALL]` | None of the special rights of root |
| `serviceAccount.automountToken: false` | No key to the API of the cluster in a pod that does not talk to it |
| `resources.limits.memory` | A pod with a leak ends, and not its node |
| `podDisruptionBudget`, `topologySpread` | Pods on different nodes and in different zones, and not all stopped at once |
| `networkPolicy.enabled` | **Off, switch it on**, together with `restrictEgress`. Only you know who may connect. `helm/examples/production` shows it |

The namespace adds a second line of defence that a mistake in a chart cannot undo. The files are in
[`kubernetes/namespace`](../kubernetes/namespace): the "restricted" standard for every pod, a closed network until a
policy opens it, a quota, and a pipeline account that can only change this namespace.

**See for yourself:** `kubectl auth can-i --list --as=system:serviceaccount:my-app:my-app -n my-app`, and
[step 7](production/kubernetes.md#7-check-the-network-rules) of the production guide for the network.

## The toolkit itself

| | Why |
|---|---|
| Checks before the first change | Folders, links, accounts, containers and services of others: when something is wrong, nothing has happened yet |
| `service.conf` is read as text | A line in it cannot run a command |
| The actions of the pipeline are pinned to a commit | A tag that somebody moves does not change what runs with the rights of this repository |
| Servers take a fixed commit | Its number [belongs to exactly these files](security.md#the-toolkit-itself), and every server has the same ones |

The tests look at the result and not only at the files: they start the examples and check the user, the capabilities,
the read-only file system and the rating of systemd. In a kind cluster, they check that Kubernetes accepts the chart
with the "restricted" standard.

## What this does not do

- It does not repair the application. Updates of the application, its libraries and its image stay the most important step.
- It does not protect the data of the application from the application. Whoever takes it over can read what it can read.
- It is no certificate for a standard such as ISO 27001 or the CIS Benchmarks. Several of these settings are asked for
  there, and the audit is still yours.
