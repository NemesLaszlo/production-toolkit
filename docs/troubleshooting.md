# Troubleshooting

Start with the log. It has the answer more often than not.

```bash
sudo ./toolkit.sh status my-app
sudo ./toolkit.sh logs my-app
```

```powershell
.\toolkit.ps1 status my-app
.\toolkit.ps1 logs my-app
```

![Does it run? Does it answer on the server? Does it answer through the proxy? Each no leads to the place to look at](diagrams/troubleshooting.png)

Then run the application by hand, with the account and the folder of the service. "It works when I start it" usually
means that your account, your PATH or your folder makes the difference:

```bash
sudo -u my-app sh -c 'cd /opt/my-app/releases/1.0.0 && ./my-app'
```

Only root and the account of the service can open `/opt/my-app`, so `cd /opt/my-app` ends with "Permission denied" for you.

## The toolkit itself

| What you see | Reason and remedy |
|---|---|
| "... is not installed, and there is no /opt/my-app/service.conf" | The name is wrong, or `service.conf` is in another folder. Give its path in the place of the name |
| "Another installation of my-app runs at the moment" | Somebody else, or a pipeline, installs right now. `history my-app` shows the result later |
| "there has to be a version such as 1.4.0 and nothing else" | `service.conf` has a digest, `latest` or a variable where the version should be. Write a version once by hand, then `update` works |
| "names several images" | Say which one gets the new version: `update my-app 1.1.0 --image ghcr.io/me/my-app` |
| "unknown key" | A typing error, or a key of a newer toolkit: update the toolkit |

## In a company network

| | |
|---|---|
| `certificate verify failed`, `unable to get local issuer certificate` | The certificate comes from the authority of the company: [Certificates](production/company.md#5-certificates-from-your-own-authority) |
| An image or a package cannot be downloaded | [Proxy](production/company.md#4-the-way-to-the-internet-leads-through-a-proxy), or [no internet](production/company.md#6-servers-without-internet) |
| It works from your computer and not from the server | [The firewall](production/company.md#2-the-list-for-the-firewall). Try it from the server |

## Linux

| What you see | Reason and remedy |
|---|---|
| `status=203/EXEC` | The program cannot be started. The execute right is missing (`chmod +x`), the `#!` line names an interpreter that is not there or ends with a Windows line ending (`sed -i 's/\r$//' file`), the program is for another processor, or SELinux forbids it (`sudo restorecon -R /opt/my-app`) |
| `status=200/CHDIR` | The account cannot open the folder. Usually it is below `/home` |
| "Only root can open /opt/my-app" | The folder is closed for other users, [on purpose](linux.md#where-to-put-the-application). Run the command with `sudo` |
| "The account ... cannot open /opt/my-app" | A folder on the way is closed for this account, often because another application has closed it for itself. The message names the folder, its group and the command that helps. Mostly the answer is [a folder of its own](linux.md#where-to-put-the-application) for each application |
| `status=226/NAMESPACE` | A `WRITABLE_PATH` was deleted. Install again |
| "Read-only file system" | The program writes outside of its folders. Add a `WRITABLE_PATH`, or use the path in `STATE_DIRECTORY` |
| "Permission denied" on port 80 or 443 | `ALLOW_LOW_PORTS=yes`, or better a [reverse proxy](reverse-proxy.md) |
| "Operation not permitted", or `status=31/SYS` | The sandbox does not allow a call to the kernel. [Loosen the one setting](hardening.md#programs-on-linux) |
| `NATIVE_SERVICE=yes`, and the start hangs | The program does not call `sd_notify`. Use `no` |
| It stops when you log out | It was never a service. Look for the process that somebody started by hand |
| Nothing in the log | The program holds its output back. Python: `ENV=PYTHONUNBUFFERED=1` |

## Windows

| What you see | Reason and remedy |
|---|---|
| "Other users can change what this service runs" | The folder is directly below `C:\`. See [where to put the application](windows.md#where-to-put-the-application) |
| "running scripts is disabled on this system" | `powershell -ExecutionPolicy Bypass -File .\toolkit.ps1 install my-app` |
| Error 1053 for a native service | The program was not written as a service. Leave `NATIVE_SERVICE` out |
| "COMMAND was not found in the PATH of the machine" | The program was installed for your user only, as Python does by default. Install it for all users, or write the full path. Python from the Microsoft Store does not work for services |
| It works by hand, but not as a service | Drive letters of network drives exist only for your user: write `\\server\share`, and choose an [account](windows.md#accounts) that may open it |
| "Waiting for the Docker engine" | Docker Desktop runs only after a user has signed in |
| The state is "failed" | The program ended with exit code 78, which means a mistake in its configuration. Repair it, then `service.ps1 start` |
| "Programs cannot be stopped with Ctrl+C on this computer" in the log | A policy of the company (AppLocker or App Control) restricts PowerShell. Programs are ended without a warning |
| "Run" in Task Scheduler does nothing | The service was stopped with `service.ps1 stop`. Start it with `service.ps1 start` |
| "lacks the right 'Log on as a batch job'" | See [Accounts](windows.md#accounts) |
| A native service does not come up | `Get-WinEvent -LogName System, Application -MaxEvents 20 \| Format-List` |

## Docker

| What you see | Reason and remedy |
|---|---|
| "permission denied" in a volume | The image runs as a user who does not own the folder. See [the container is disposable](docker.md#the-container-is-disposable) |
| "is a directory" for a file | The file did not exist when the container was created. Delete the empty folder, create the file |
| "port is already allocated" | `sudo ss -ltnp \| grep :8080` shows who has it. On Windows: `Get-NetTCPConnection -LocalPort 8080` |
| "Operation not permitted" or "Read-only file system" in a container | Too few rights for this image. [Which message belongs to which setting](hardening.md#containers) |
| "exec format error" | The image is for another processor. `docker image inspect -f '{{.Architecture}}' IMAGE` |
| Exit code 137 | It was killed: too little memory (`journalctl -k \| grep -i oom`), or it did not stop within `STOP_TIMEOUT` |
| Every stop takes exactly 30 seconds | The application does not get the signal. See [an image that fits](docker.md#an-image-that-fits) |
| "connection refused" to a database on the same host | Inside a container, `localhost` is the container. `DOCKER_OPTION=--add-host=host.docker.internal:host-gateway`, then `host.docker.internal` |
| "no space left on device" | `docker system df`. `docker image prune -a` deletes images without a container, also the one that you would go back to |

## Installer

| What you see | Reason and remedy |
|---|---|
| "already exists, and this toolkit did not create it" | Something else has the name. The toolkit never touches it. |
| "did not answer within 60 seconds" | Try the address on the server: `curl -v http://127.0.0.1:8080/health`. Does the start only take longer? Raise `HEALTH_TIMEOUT` |
| `$'\r': command not found` | A Windows program changed the line endings of the scripts. `sed -i 's/\r$//' linux/*.sh` |
| A change in `compose.yaml` has no effect | The service runs with the copy from the last installation. Install again |
| The new image is not used | The tag was moved, and the old image is still on the computer. Name [versions](operations.md#versions), or run `docker pull` first |
