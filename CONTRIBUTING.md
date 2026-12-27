# Contributing

Bug reports and pull requests are welcome. For anything larger than a small fix, open an issue first, so that we agree on
the change before you spend time on it.

## Tests

The tests install real services. Run them in containers or on a machine for tests, not on a server that matters.

| | Needs |
|---|---|
| `bash tests/linux/run-in-docker.sh` | Docker. Runs everything for Linux in throwaway containers with systemd |
| `Invoke-Pester tests\windows\Config.Tests.ps1, tests\windows\Run.Tests.ps1, tests\windows\Scripts.Tests.ps1` | Windows and [Pester](https://pester.dev) 6. Installs nothing |
| `Invoke-Pester tests\windows\Services.Tests.ps1` | Windows as administrator, on a machine for tests. The tag `Docker` needs Windows containers |
| `Invoke-Pester tests\windows\Iis.Tests.ps1` | Windows Server as administrator, on a machine for tests. Pester 6, Python 3 and Git, for its openssl. Installs IIS |
| `Invoke-Pester tests\windows\IisApp.Tests.ps1` | The same machine. Pester 6 and the .NET 10 SDK. Installs IIS and the .NET Hosting Bundle |
| `Invoke-Pester tests\windows\ByHand.Tests.ps1` | The same machine. Runs the commands of the guides for Windows in `docs/by-hand`. The tags are `ByHandIis` and `ByHandService` |
| `bash tests/docker-images.sh` | Docker |
| `bash tests/prepare-app.sh` | Docker. Runs the examples of [Prepare your application](docs/prepare-app.md) |
| `bash tests/kubernetes-deploy.sh` | Bash |
| `bash tests/helm.sh` | Helm and Docker |
| `bash tests/helm-install.sh` | Helm and a [kind](https://kind.sigs.k8s.io) cluster |
| `bash tests/by-hand-kubernetes.sh` | Docker, Helm 4 and a new kind cluster. Runs the commands of [Deploy to Kubernetes](docs/by-hand/kubernetes.md) |
| `bash tests/reverse-proxy.sh` | Docker and openssl |
| `bash tests/rollout.sh` | Bash |
| `dotnet run --project ai/dotnet/AiParts.Tests` | .NET 10 |
| `bash tests/ai/jobs.sh`, `bash tests/ai/factory.sh` | Docker and .NET 10, and Git |
| `python3 tests/ai/search_test.py search.json` | Python, and the [description of the API](https://raw.githubusercontent.com/Azure/azure-rest-api-specs/e5e59f73918da507f1295b2d6e7b6667206c7ae6/specification/search/data-plane/Search/stable/2026-10-01/search.json) as `search.json` |
| `npm --prefix site ci`, then `npm --prefix site run preview` | Node.js 24. Shows the website with your changes, and names broken links |

The checks of the code:

```bash
docker run --rm -v "$PWD:/mnt" koalaman/shellcheck:v0.12.0 toolkit.sh linux/*.sh linux/lib/*.sh by-hand/*/*.sh docker/*.sh kubernetes/*.sh pipeline/*.sh examples/production/*.sh tests/*.sh tests/linux/*.sh tests/linux/image/*.sh tests/ai/*.sh agents/factory/*.sh
pwsh -c 'Invoke-ScriptAnalyzer -Path . -Recurse -Settings PSScriptAnalyzerSettings.psd1'
```

## Pull requests

- Add a test that fails without your change.
- A new key of `service.conf` works on Linux **and** Windows, or is refused with a reason where it cannot. It gets a line
  in `docs/configuration.md`.
- No new dependencies on the server: Bash and the usual tools of a distribution, or Windows PowerShell 5.1. The scripts
  for Windows stay ASCII.
- Update the docs, and add a line under the date in `CHANGELOG.md` when users will notice the change.
- The diagrams are made with [draw.io](https://www.drawio.com). Change the `.drawio` file and export it again as PNG, at
  200 % with a border of 10. When a change makes a diagram wrong, correct the diagram in the same pull request.
  The number of a step is a dark circle with a white number, at the corner of its box or on its arrow. Numbers run from left to right or from
  top to bottom.
- `AGENTS.md` lists the things that must not change. It also describes the Claude Code setup the maintainer works with;
  you do not need it.

The repository has the license [PolyForm Shield 1.0.0](LICENSE). By opening a pull request you confirm that you own the
rights to your change, or that their owner allows this, and you give László Nemes the right to use, change, publish and license it without limits, as a part of this
repository and elsewhere. The copyright of the change stays where it is.
