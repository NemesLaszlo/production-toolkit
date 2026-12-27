# production-toolkit

@AGENTS.md

`AGENTS.md` (imported above) owns the loop, the landing rules and everything about this repo. `REVIEW.md` holds the
review questions. This file holds only what Claude Code needs on top of them.

Scripts, a Helm chart, tested parts and guides that bring an application into production on Linux, Windows, Docker or
Kubernetes, add AI features to it, and let coding agents work on it. Others copy from it into their own repositories, which the license allows
(PolyForm Shield, `LICENSE`), so everything here has to run once its placeholders are filled in, and explain itself. The guides are also
published as a website.

## Where to work

A file without a folder is in the same folder as the file named before it in that cell. Paths start at the root of the repository.

| If the task touches... | Work in | Read first | Proven by |
|---|---|---|---|
| A key of `service.conf` | `linux/lib/config.sh` **and** `windows/config.ps1` | `docs/configuration.md` | `tests/linux/config.sh`, `tests/windows/Config.Tests.ps1` |
| Creating, installing, updating, checking, removing on Linux | `linux/`, `toolkit.sh` | `docs/linux.md`, `docs/design.md` | `tests/linux/run-in-docker.sh` |
| The same on Windows, the runner, and applications in IIS | `windows/`, `toolkit.ps1` | `docs/windows.md`, `docs/design.md` | `tests/windows/Run.Tests.ps1`, `Scripts.Tests.ps1`; `Services.Tests.ps1` and `IisApp.Tests.ps1` in the pipeline |
| Dockerfiles, and the check of an image | `docker/` | `docs/deploy/docker-image.md` | `tests/docker-images.sh` |
| Rights and the sandbox | `linux/`, `windows/`, `helm/` | `docs/hardening.md` | the tests of that platform |
| The chart, or what a cluster needs around it | `helm/`, `kubernetes/` | `docs/kubernetes.md` | `tests/helm.sh`, `tests/kubernetes-deploy.sh`; `tests/helm-install.sh` in the pipeline |
| Proxies, several servers, deploy scripts | `reverse-proxy/`, `pipeline/` | `docs/reverse-proxy.md`, `docs/production/several-servers.md` | `tests/reverse-proxy.sh`, `tests/rollout.sh`; IIS and `pipeline/deploy.ps1` in the pipeline, `pipeline/deploy.sh` in `tests/linux/run-in-docker.sh` |
| AI features | `ai/` | `docs/ai/README.md` | `ai/dotnet/AiParts.Tests`, `tests/ai/jobs.sh`, `tests/ai/search_test.py` |
| The skeleton for coding agents in other repositories | `agents/` | `docs/ai/coding-agents.md` | `tests/ai/factory.sh`; the workflows only by actionlint in the pipeline |
| A guide step by step, without `service.conf` | `docs/by-hand/`, `by-hand/` | the page next to it in `docs/deploy/` | `test_by_hand_*` in `tests/linux/services.sh`, `tests/windows/ByHand.Tests.ps1` and `tests/by-hand-kubernetes.sh` in the pipeline. They run the commands of the page |
| A guide or a diagram | `docs/` | the guide next to it | `npm --prefix site run build`, which finds broken links between the pages; the pipeline checks the others |
| The website | `site/` | the comments in `site/build.mjs` | the same build, and a look at `npm --prefix site run preview` |

`agents/` is a product of this repository. The rules for working **on** it are in `AGENTS.md` and `.claude/`. Do not mix them
up.

## Rules

- Run the loop without being asked: `start-work` before the first edit of a code change, `review-code` after the
  last one, `finish-work` before saying anything is done. Say in one line which step you are on.
- Query Microsoft Learn (in `.mcp.json`) or Context7, if you have it, before coding against a library, SDK, CLI tool or
  GitHub action.
- Never run a test that installs something on this computer (`AGENTS.md`, Commands and checks).
- Models: agents that plan, investigate or review correctness run on **fable**; agents that build, and the design side
  of reviews, run on **opus**. Never downgrade an agent without asking.
- Builders do the building: a task or a fix goes to its builder agent, unless it is a one-line change.
- Ask questions as a choice of options with a recommendation first, one decision at a time.
- Apply `/unslop` to every commit message, report, plan, doc edit and comment.

## Agents

Each agent ends with project notes: what matters in this repo for its job.

| Agent | Role | Model |
|---|---|---|
| Feature Planner (`feature-planner`) | Plans for both platforms and for services that are already installed, read-only | fable |
| DeepDive (`deepdive`) | Root causes in systemd, Task Scheduler, Docker, the chart and the AI parts, read-only | fable |
| Security Vulnerability Scanner (`security-vulnerability-scanner`) | Rights, quoting, secrets and foreign property, read-only | fable |
| Clean Code Architect (`clean-code-architect`) | Bash, PowerShell, the chart, the C# and Python parts, tests, examples, guides | opus |
| DevOps Automator (`devops-automator`) | The workflows of this repository and the build of the website | opus |

## Which skill runs which agent

| Step | Skill | Agents |
|---|---|---|
| Start | `start-work` | `plan-feature` (Feature Planner) drafts, `review-plan` (fresh reviewers) reviews |
| Build | `implement` | Clean Code Architect or DevOps Automator, per task |
| Review | `review-code` | fresh reviewers; fixes by the builder that owns each file |
| Finish | `finish-work` | main context |
| Any | `investigate` | DeepDive |
| Before a larger change lands | `security-scan` | Security Vulnerability Scanner |

## Hand-offs between agents

- Bug: DeepDive (`investigate`) → the builder that owns the file, with the handoff as its brief, or `plan-feature`
  when the fix has several tasks → `review-code`.
- Security: Security Scanner (`security-scan`) → the owner's yes for a sensitive area (`REVIEW.md`) →
  the builder that owns each file → `review-code`.
- A new key: one task for both platforms with their tests, then one for `docs/configuration.md`, `service.conf.example`, the
  guides and `CHANGELOG.md`.
- A new guide: Clean Code Architect (text, diagram, and of `site/` only its line in the list of pages) → a look at the built website.
