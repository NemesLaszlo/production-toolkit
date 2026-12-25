# Scheduled jobs

A `SCHEDULE` turns a program or a container into a job. On Linux it becomes a systemd timer, on Windows a scheduled task
with a trigger.

```ini
NAME=nightly-report
TYPE=program
COMMAND=./report
SCHEDULE=daily 03:00
JOB_TIMEOUT=60
```

| `SCHEDULE` | |
|---|---|
| `daily 03:00` | Every day |
| `weekly Mon,Thu 03:00` | On these days |
| `every 15m`, `every 6h` | The first run is one interval after the installation or the start of the computer on Linux, after the installation on Windows |

The time is the local time of the computer. For something else on Linux, such as the last day of the month, use
`sudo systemctl edit my-job.timer` with an `OnCalendar` line.

```bash
sudo systemctl start nightly-report          # run it now, and wait for the end
systemctl list-timers nightly-report.timer
journalctl -u nightly-report
```

```powershell
.\windows\service.ps1 start nightly-report   # run it now
.\windows\service.ps1 status nightly-report  # last exit code and next run
.\windows\service.ps1 log nightly-report
```

![A run is skipped while the last one works, stopped after JOB_TIMEOUT, and reports its success to the monitoring](diagrams/jobs.png)

## What to know

- **Two runs never overlap.** A run that is due while the last one still works is skipped.
- **Set `JOB_TIMEOUT`.** Without it, a run that hangs blocks all later ones, and nobody notices.
- **After a downtime,** a missed `daily` or `weekly` run is made up for once, soon after the start.
- **Avoid 02:00 to 03:00** when a job must run exactly once. In the night when the clocks change, that hour is missing or
  comes twice.
- **A failed run is not repeated** before the next one is due. A job that can be repeated safely should do that itself.
- **Nobody reads the log of a job that works.** Let the job report to something that raises an alarm when the report does
  not come, such as [Healthchecks](https://healthchecks.io) or the monitoring you already have: `curl` its address as the
  last step. An alarm only for errors stays silent when the job does not run at all.

## A job that can be trusted

[`examples/job`](../examples/job/service.conf) backs up a Docker volume and shows the pattern:

1. Write to a temporary name.
2. Rename it when it is complete. A file with the final name is therefore never half a backup.
3. Only then delete the old ones. When the backup fails, the old ones stay.
4. End with an exit code other than 0 when something went wrong (`sh -e`), so that the failure is visible.

Two more go further: [`examples/files-backup`](../examples/files-backup/service.conf) writes an encrypted copy to another
place, on Linux and Windows, and [`examples/production`](../examples/production) backs up a database.

This example copies files while the application may write to them. That is fine for documents, but **not for a database**:
use its own tool (`pg_dump`, `sqlite3 .backup`, `BACKUP DATABASE`), or stop the service during the copy. And try to restore
a backup once, before you need it.
