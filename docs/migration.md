# Moving from the old repositories

This toolkit replaces three repositories from 2022:

| Old repository | Now |
|---|---|
| Windows-and-Systemd-Service-Installer-Uninstaller | `TYPE=program`, on Windows with `NATIVE_SERVICE=yes` |
| Systemd-service-automation | `TYPE=docker` on Linux |
| Task-Scheduler-automation | `TYPE=docker` on Windows |

![Each of the three old repositories, and the type in service.conf that replaces it](diagrams/migration.png)

## Steps

1. Write a `service.conf`. The values are at the top of the old script and in its `docker run` line:

   | Old | New |
   |---|---|
   | `SERVICE_NAME`, `$TaskName`, `$serviceName` | `NAME`, in lower-case letters |
   | `DOCKER_IMAGE`, `$DockerImage` | `IMAGE` |
   | `-p 80:80` | `PORT=80:80` |
   | `--mount type=bind,source=$PWD/settings.json,target=/app/settings.json` | `VOLUME=./settings.json:/app/settings.json` |
   | `SERVICE_PATH`, `$binaryPath` | `COMMAND` |

2. Check it: `sudo ./linux/install.sh --config service.conf --check`, or `.\windows\install.ps1 -Config service.conf
   -Check`. When the old service has the same name, the check refuses it. That is right: go on with step 3.
3. Save data that is only inside the old container. The old scripts did not use volumes:
   `docker cp <container>:/path ./backup`
4. Remove the old service:

   ```bash
   sudo systemctl disable --now my-service
   sudo rm /etc/systemd/system/my-service.service
   sudo systemctl daemon-reload
   docker rm -f <container>
   ```

   ```powershell
   Unregister-ScheduledTask -TaskName MyTask    # or for a service: sc.exe delete MyService
   docker rm -f <container>
   ```

   Do not use the old uninstall scripts for Docker: they delete every container of the same image, also those that
   belong to something else.
5. Install: `sudo ./linux/install.sh --config service.conf`, or `.\windows\install.ps1 -Config service.conf`.

## What is different

- Programs ran as root. Now they have an account with few rights. A program that writes files needs a `WRITABLE_PATH`.
- Running the script again only restarted the service, and changed settings had no effect. Now it updates.
- The task ran with your user name and password, and ended when the password changed. Now it needs none.
- The container was started once. Now it is started again when it ends, and its output is in a log.
