# Contributing

Bug reports and pull requests are welcome. For anything larger than a small fix, open an issue first, so that we agree on
the change before you spend time on it.

## Tests

The tests install real services. Run them in containers or on a machine for tests, not on a server that matters.

| | Needs |
|---|---|
| `bash tests/linux/run-in-docker.sh` | Docker. Runs everything for Linux in throwaway containers with systemd |
| `Invoke-Pester tests\windows\Config.Tests.ps1, tests\windows\Run.Tests.ps1` | Windows and [Pester](https://pester.dev) 6. Installs nothing |
| `Invoke-Pester tests\windows\Services.Tests.ps1` | Windows as administrator, on a machine for tests. The tag `Docker` needs Windows containers |
| `Invoke-Pester tests\windows\Iis.Tests.ps1` | Windows Server as administrator, on a machine for tests. Pester 6, Python 3 and Git, for its openssl. Installs IIS |
| `bash tests/helm.sh` | Helm and Docker |
| `bash tests/helm-install.sh` | Helm and a [kind](https://kind.sigs.k8s.io) cluster |
| `bash tests/reverse-proxy.sh` | Docker and openssl |
| `bash tests/rollout.sh` | Bash |
| `npm --prefix site ci`, then `npm --prefix site run preview` | Node.js 24. Shows the website with your changes, and names broken links |

The checks of the code:

```bash
docker run --rm -v "$PWD:/mnt" koalaman/shellcheck:v0.12.0 linux/*.sh pipeline/*.sh examples/production/*.sh tests/*.sh tests/linux/*.sh tests/linux/image/*.sh
pwsh -c 'Invoke-ScriptAnalyzer -Path . -Recurse -Settings PSScriptAnalyzerSettings.psd1'
```

## Pull requests

- Add a test that fails without your change.
- A new key of `service.conf` works on Linux **and** Windows, or is refused with a reason where it cannot. It gets a line
  in `docs/configuration.md`.
- No new dependencies on the server: Bash and the usual tools of a distribution, or Windows PowerShell 5.1. The scripts
  for Windows stay ASCII.
- Update the docs, and add a line under *Unreleased* in `CHANGELOG.md` when users will notice the change.
- The diagrams are made with [draw.io](https://www.drawio.com). Change the `.drawio` file and export it again as PNG, at
  200 % with a border of 10.
- `AGENTS.md` lists the things that must not change. It also describes the Claude Code setup the maintainer works with;
  you do not need it.

By opening a pull request you agree that your contribution is licensed under the [MIT License](LICENSE).
