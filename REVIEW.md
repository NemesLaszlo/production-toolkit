# Review

What every review of a change checks, whoever does it. Each point is a yes-or-no question. A "no" blocks the change,
unless the owner accepts it with the reason recorded.

## Always

1. **Checks.** Are shellcheck and PSScriptAnalyzer clean, and do the tests pass on every platform the change touches, with
   the counts recorded? Does the report say what was not run?
2. **The plan.** Does the change do what its plan or issue says, all of it and only that?
3. **Invariants.** Does it leave the hard invariants in `AGENTS.md` alone, or name the owner's decision?
4. **Tests.** Is new behaviour covered by a test that fails without it, and a bug fix by one that reproduced the bug?
5. **Secrets.** No passwords, tokens or names of real servers anywhere, messages of the scripts included?
6. **Docs.** Did `docs/`, `README.md`, `service.conf.example`, the examples and `CHANGELOG.md` move with it?
7. **Dependencies.** Does it still run with nothing but Bash or Windows PowerShell 5.1 on the server?
8. **Evidence.** Does every claim in the report point at a test, a capture or a measured number?

## Sensitive areas

On top of those in `.claude/skills/review-code/lenses.md`:

- **Rights:** `check_folder_safety`, `Assert-FolderSafety`, `Initialize-Folder`, accounts, the sandbox.
- **Removal:** everything that stops or deletes a service, a task, a container or a folder.
- **Quoting:** `unit_quote`, `exec_line`, `ConvertTo-CommandLine`.
- **Release:** `.github/workflows/`, `LICENSE`.

A finding here is never fixed without the owner's yes, and a blocker here is never waived.

## Project lenses

`(correctness)` runs on fable, `(design)` on opus.

### safe-update (correctness)

Applies when: an installer or the runner is in the scope. Applies to plans: yes.

Stop the script in your mind after each line. Is the old version still running, or can it be brought back? Is there a
check that could come earlier? What happens to a job that is running at that moment, to a container when the docker
command is killed, and when the installer is started twice?

### both-platforms (correctness)

Applies when: `linux/`, `windows/` or `docs/configuration.md` is in the scope. Applies to plans: yes.

Does each key do the same on Linux and Windows, or does the documentation name the difference? Does it hold for a
program, a container, a Compose project and a job? With spaces, quotes, `%`, `$` and letters outside of ASCII in the
values?

### least-privilege (correctness)

Applies when: an account, a file mode, an access rule, a sandbox option or the chart is in the scope. Applies to
plans: yes.

What does somebody get who takes over the application, or who has an ordinary account on the computer? Can they change
what root or SYSTEM will run, read a secret, or reach another service?
