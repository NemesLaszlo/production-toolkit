# Start a new project

This page is the way through the whole repository, from an idea to an application in production. Each step says what to copy, and
where to read more. Leave out what you do not need.

![Eight steps: say what done is, rules for agents, a thin slice, AI parts, describe how it runs, pipeline, production, keep it healthy. Under most steps is the folder to copy from, or the guide](diagrams/new-project.png)

Get the toolkit first, and keep it next to your project:

```bash
git clone https://github.com/NemesLaszlo/production-toolkit.git
```

## 1. Say what "done" is

Copy [`agents/templates/spec.md`](../agents/templates/spec.md) and fill in one page: who needs it, what they can do afterwards, and how each
point is checked. It takes an hour, and it is the same page for people and for agents.

Decide now, because it is expensive later:

- [ ] Who may use it, and how do they sign in?
- [ ] Which data does it keep, and what happens if they are lost?
- [ ] One server, several, or Kubernetes? [Which way to run it](choosing.md) helps.
- [ ] Is it used inside a company? Then ask for the [things that take weeks](production/company.md) today: names, certificates, firewall.

## 2. Rules for agents, if you use them

Write an `AGENTS.md` with the commands that build and test, the layout, and the rules that nobody can guess. Half a page is enough. Then
[coding agents](ai/coding-agents.md) shows the next steps, from one loop to a small factory.

## 3. Build a thin slice

One screen, one table, one button, through all layers. Build in from the first day what is hard to add later:

- [ ] `/health` answers 200 when the application can work. The installer, the load balancer and Kubernetes all ask it.
- [ ] Settings come from environment variables or a file outside of the application. No secret is in the repository.
- [ ] Logs go to the standard output.
- [ ] It ends cleanly within some seconds when it gets the signal to stop.
- [ ] It runs without root, and writes only to one folder.
- [ ] It works with two copies: no state in memory that the other copy needs, and no timer that would run twice.

## 4. Add the AI parts

Only where code cannot decide. [AI in an application](ai/README.md) helps to choose, and says which files to copy from
[`ai/`](../ai):

| Feature | Copy |
|---|---|
| Every call to a model | `AiSetup.cs`, `ModelCall.cs`, `PromptText.cs`, and the `Ai` section of the [example](../ai/dotnet/Example/appsettings.json) |
| Work that takes longer than some seconds | `JobTable.cs`, `JobWorker.cs`, and `ai/jobs/postgresql.sql` or `sqlserver.sql` |
| Answers from documents | `ai/search/`, `FileCheck.cs`, `DocumentSearch.cs`, `PromptContext.cs`, `Citations.cs` |
| Choosing from a long list | `EmbeddingBatches.cs`, `Catalogue.cs`, `VectorIndex.cs` |
| Texts that a person and a model both write | `Section.cs` |

Every one of them gets a switch in the settings. Collect twenty test questions before the first prompt.

## 5. Describe how it runs

[Deploy your first app](first-app.md) has one short page for each platform. The files to start from:

| You run | Copy | Guide |
|---|---|---|
| A program | [`examples/program`](../examples/program) | [Linux](linux.md), [Windows](windows.md) |
| A container | [`examples/docker`](../examples/docker) | [Docker](docker.md) |
| Several containers | [`examples/compose`](../examples/compose) | [Docker](docker.md) |
| An application with its database | [`examples/production`](../examples/production) | [Docker in production](production/docker.md) |
| A job at a certain time | [`examples/job`](../examples/job) | [Scheduled jobs](scheduled-jobs.md) |
| Kubernetes | [`helm/service`](../helm/service) and [`helm/examples`](../helm/examples) | [Kubernetes](kubernetes.md) |

Put `service.conf` or your values into the repository of the application, because they belong to its version. Secrets stay out of it: they are in
`ENV_FILE` on the server, or in a Secret of the cluster.

## 6. A pipeline

Build once, give the result a version, and bring the same result to every environment. [`pipeline/`](../pipeline) has the scripts. Those
on the server accept nothing but a version, so a stolen key of the pipeline cannot run commands. [Operations](operations.md) shows how
to connect them.

## 7. Production

Follow one of the [production guides](production/README.md) from top to bottom. Do it with the thin slice, before the application is
finished. Everything that is difficult about a server is then solved while nobody is waiting.

## 8. Keep it healthy

- [ ] Updates for the system and the packages arrive by themselves, as pull requests or at night.
- [ ] A backup was restored for a test, and the date is written down. [Operations](operations.md) shows how.
- [ ] Somebody gets a message when it does not work, and it is not the customer who sends it.
- [ ] Every bad answer of the AI became a [test question](ai/quality.md).
- [ ] What you learned is written down where the next project finds it.
