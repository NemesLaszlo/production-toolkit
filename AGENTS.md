# Agent workflow

How work happens in this repository, for any person or coding agent. Claude Code imports this file from `CLAUDE.md`.
The setup is [claude-code-harness](https://github.com/NemesLaszlo/claude-code-harness), cut down to what a small
toolkit needs. Contributors do not have to use it; `CONTRIBUTING.md` is enough for a pull request.

## The loop

| Step | Skill | What happens |
|---|---|---|
| Start | `start-work` | Reads the repo's state and sizes the change. Small: build it. Otherwise `plan-feature` drafts `_Plans/<topic>-YYYY-MM/PLAN.md`, `review-plan` reviews it, the owner approves. No code before that. |
| Build | `implement`, or directly for a small change | One builder agent per task, each with its test. |
| Review | `review-code` | Scope resolved with git, depth by size and risk, every finding refuted with quoted evidence, fixes re-reviewed until clean. |
| Finish | `finish-work` | Docs moved, checks with their numbers, a report with proposed commit messages. |

Also: `investigate` (root cause before fixing a bug you do not understand), `security-scan` (before a larger change lands),
`unslop` (every text a person will read).

A change is **small** when it touches a few files and none of the keys of `service.conf`, chart values, the installation
order, accounts and rights, or the workflows. Anything else gets a plan.

## How a change lands

- Nothing is committed or pushed unless the owner asks. Never stash, reset, clean or check out over uncommitted work.
- Contributors open a pull request against `main`; the checks in `ci.yml` and `codeql.yml` must pass.
- A commit holds one coherent change with its tests and docs, staged by name. The subject says what changed, in the
  imperative; the body says why. No plan or finding ids, no AI co-author trailers or "Generated with" lines.
- Never force-push `main`.

## Plans and evidence

Plans (`_Plans/`) and review packs (`.local/`) are git-ignored: they stay on the machine. A claim that something works
points at its proof: a test that fails without the change, the output of a
real installation, or a measured number. Say
plainly what was not verified, above all what only the pipeline can run.

## Models

Agents that plan, investigate or review correctness run on **fable**; agents that build, and the design side of
reviews, run on **opus**. A review's serious findings are refuted by the model that did not find them. When fable is
not available, name opus for the run and record that the second opinion was lost.

## Working together

- Uncommitted changes that are not yours belong to someone: never overwrite, stage or revert them; ask.
- Test runs for different distributions may run at the same time, if the memory allows it (about 1 GB each). Review
  agents read, never run them.

## Never

- Write code for a plan-size change before the plan is approved, or call work done before `review-code` is clean.
- Read or print secrets. Never put a key or the name of a real server in code, a test, a sample, a doc or a commit.
- Weaken a test, an analyzer, a warning setting or a review step to make a change pass.
- Change an invariant below without the owner's decision recorded.

## This repository

### Layout

| Path | What |
|---|---|
| `toolkit.sh`, `toolkit.ps1` | The commands that the guides use. They find the `service.conf` of a name and call the scripts below. Keep both alike |
| `linux/` | One script for each task: `new.sh`, `install.sh`, `update.sh`, `audit.sh`, `uninstall.sh`. `lib/` has what they share: `config.sh` reads `service.conf`, `checks.sh` looks before the first change, `units.sh` writes systemd units, `audit.sh` has what `audit` and the check of the way step by step look at, `common.sh` has the rest |
| `windows/` | The same with `.ps1`, and `service.ps1` for daily work. `config.ps1` reads `service.conf`, `checks.ps1` looks before the first change, `accounts.ps1` creates and removes the accounts of services and their rights, `iis.ps1` sets up IIS. `run.ps1` looks after an installed service, and is copied there together with `lib.ps1` and `run.cs` |
| `by-hand/` | Files to copy and small scripts for the guides without `service.conf`. Each script does one thing. Those for Windows use the functions in `windows/`, and `production-check.sh` those in `linux/lib/` |
| `docker/` | Dockerfiles to copy, `build.sh` and `check.sh`, which tells whether an image is fit for production |
| `helm/` | The chart for Kubernetes, in folders by topic, and example values |
| `kubernetes/` | `deploy.sh`, which installs and updates with the chart, and what a cluster needs around it: namespace, Gateway, monitoring, secrets |
| `pipeline/` | Deploy scripts for a server that accept nothing but a version, and `rollout.sh` for several servers |
| `reverse-proxy/` | Configurations for nginx, Apache and IIS, and HAProxy for several servers |
| `ai/` | Parts for AI features to copy: `dotnet/` (C#, with an example application), `search/` (Azure AI Search), `jobs/` (a queue in the database) |
| `agents/` | A skeleton for coding agents in other repositories: gates, scripts, workflows, templates. Not used by this one |
| `examples/` | One folder for each type. The tests install them |
| `tests/` | See the table in `docs/design.md` |
| `site/` | Builds the website from the Markdown files of the repository. A new page also gets a line in `site/build.mjs` |
| `docs/` | Guides linked from `README.md`, `deploy/` with one short page for each platform, `by-hand/` with the same step by step (the tests run the commands of these pages), `scripts.md` with what each script does, `production/` with the step by step guides, `hardening.md` with every security setting, and the diagrams (`.drawio` with its `.png`) |

### Commands and checks

```bash
docker run --rm -v "$PWD:/mnt" koalaman/shellcheck:v0.12.0 toolkit.sh linux/*.sh linux/lib/*.sh by-hand/*/*.sh docker/*.sh kubernetes/*.sh pipeline/*.sh examples/production/*.sh tests/*.sh tests/linux/*.sh tests/linux/image/*.sh tests/ai/*.sh agents/factory/*.sh
bash tests/linux/run-in-docker.sh debian:13         # also ubuntu:26.04, ubuntu:24.04, rockylinux/rockylinux:10 and :9
bash tests/helm.sh && bash tests/kubernetes-deploy.sh
bash tests/docker-images.sh
bash tests/prepare-app.sh                            # the programs in docs/prepare-app.md, with a real database
bash tests/reverse-proxy.sh
bash tests/rollout.sh
dotnet run --project ai/dotnet/AiParts.Tests
bash tests/ai/jobs.sh && bash tests/ai/factory.sh
python3 tests/ai/search_test.py search.json          # the file is linked in CONTRIBUTING.md
npm --prefix site ci && npm --prefix site run build      # `run preview` shows it on this computer
```

```powershell
Invoke-ScriptAnalyzer -Path . -Recurse -Settings PSScriptAnalyzerSettings.psd1
# With PowerShell 5.1 and 7. They change nothing outside of a temporary folder
Invoke-Pester tests\windows\Config.Tests.ps1, tests\windows\Run.Tests.ps1, tests\windows\Scripts.Tests.ps1
```

`tests/windows/Services.Tests.ps1`, `tests/windows/Iis.Tests.ps1`, `tests/windows/IisApp.Tests.ps1`, `tests/windows/ByHand.Tests.ps1`, `tests/helm-install.sh` and `tests/by-hand-kubernetes.sh` change the machine or a cluster. Leave them to the
pipeline, or to a machine for tests.

### Environment and tests

- Docker is needed for the tests of Linux, of the chart (with Helm), of the proxies (with openssl) and of the job queue (with
  .NET 10). `tests/linux/run-in-docker.sh` starts machines with their own systemd and Docker, runs the tests and removes them.
- `./linux/install.sh --config FILE --print` and `windows\install.ps1 -Config FILE -Print` change nothing.
  The first shows the units, the second the settings of the service. Neither runs the checks of the computer, as `--check` and
  `-Check` do, and both show the values of `ENV`: use an example, not a real configuration.
- .NET 10 for `ai/dotnet`, Python 3.10 for `ai/search`, Node.js 24 for `site/`. The parts for AI are tested with
  small servers that answer like a model, and the job queue in real databases in Docker. No test needs a key or an account.
- Services on Windows, IIS and the chart in a cluster need a machine for tests or kind; the pipeline runs them, and also
  actionlint and the check of external links. No test here uses Azure AI Search, a model or a service
  in a cloud. Each guide names what
  was not tested.

### Hard invariants and one-way doors

- A `service.conf` that worked keeps working: keys are added, never renamed or removed, and a default does not change
  without the owner's decision. The same goes for the values of the chart.
- `service.conf` is parsed, never sourced or executed.
- Every check comes before the first change. Exit codes: 0 done, 1 rolled back, 2 nothing changed.
- The examples show the strict way: no root, no capabilities, a read-only file system, a fixed version, `127.0.0.1`. A
  setting that is loosened has a comment that says why, and `docs/hardening.md` stays complete.
- Never delete data. Never stop, change or remove a service, task or container without the marker or label of the
  toolkit.
- The marker line in units, the label `production-toolkit.service`, the task folder and
  `%ProgramFiles%\production-toolkit` stay: they are how installed services are found again.
- An installed Linux service does not need the toolkit to run.
- The website has one package for Markdown and one for its font, and loads nothing from other servers.
- No new dependencies on the server: Bash and the usual tools, or Windows PowerShell 5.1. The scripts for Windows work in
  PowerShell 7 too, and every test runs in both. Files in `windows/` stay ASCII.
- Text in the scripts is meant for the person who has to repair something: what is wrong, and the command that helps.
- The parts in `ai/` stay short and can be copied one by one. They are no package. What was not tried against a real service is
  named in its guide.
- Nothing from a private project: no product names, server names or internal details in examples, tests and docs.

### Versions

There are no releases. `main` is what counts, and a server takes a fixed commit. A change that users notice gets a line in
`CHANGELOG.md` under its date, and `version` in `helm/service/Chart.yaml` goes up when the chart changes.
