# Coding agents

One developer with an agent is fast. A team with ten agents has a new problem: more code than anybody can read, made after ten
different sets of instructions. This guide shows how to let agents work in a repository so that the result is measured, and a person
answers for it.

> **The files in [`agents/`](../../agents) are a skeleton, not a finished product.** They show how the parts fit together, with GitHub and
> Claude Code as the example. A real one in a company has many more decisions in it, and only your team can make them. They are
> [listed below](#what-your-company-has-to-decide), and it is worth talking about them before the first run.

## First the loop

![A person writes down what done means. The agent makes one small change, a check without a model says yes or no, and the message goes back to the agent. If it still fails after a few rounds it stops. If it passes, a person reads it](../diagrams/agents-loop.png)

This is the thermostat of every factory: a goal, something that measures, something that acts. The agent is the part that acts. How
good the result is depends on the part that measures.

- **The check is not a model**, and the agent cannot change it. A build, a test, a rule, a count. The list of protected files is yours: the
  skeleton protects the end-to-end tests, and a person looks at changes of the others.
- **One small change for each round.** It is easy to check, easy to read, and easy to throw away.
- **It can only get better.** With 150 old warnings, the limit is 150 today, 149 tomorrow, and never 151 again.
- **It stops.** After a few rounds without success a person looks at it. An agent that must become green finds the cheapest green.

Can you not say what measures it? Then it is no work for a loop. Work on it together with an agent, in a conversation.

## Then the factory

![A ticket gets a label from a person. An agent writes a one-page spec, gates check it, the owners read and merge it. A second label starts the agent that writes code and tests. Gates check it, the usual checks run, and an engineer merges with their name](../diagrams/agents-factory.png)

A factory is no bigger agent. It is a line of such loops, with one way through it for every ticket. Each station has three parts: an
agent with a narrow job, a gate that is no model, and a person who signs.

![Context, knowledge, skills, triggers, a sandbox and a model are shared by the team in one place. A pull request is the only way out, and a person merges it](../diagrams/agents-parts.png)

On your own computer you work as you like. What decides the result moves out of the laptops into the repository: the rules, the
knowledge and the gates. Then the same ticket gives the same kind of change, whoever starts it, and an improvement reaches everybody
with one merge.

### The spec

One page that says what done means, before anybody writes code: [`agents/templates/spec.md`](../../agents/templates/spec.md).

- **Done means** is a numbered list, and each point ends with "Checked by: ...". A point that nobody can check is not finished yet.
- **Must stay true** and **Watch out** come from people who have run the system: the rounding error of last year, the customer in another
  time zone. The model cannot know them.
- Product and technology approve it. After that the agent can read it, and not change it.

### What the agent gets

![Skill, rules and knowledge are written by the team and reviewed. Spec and ticket are what the agent works on, and never orders. It may read, change files and run one command](../diagrams/agents-prompt.png)

[`run-agent.sh`](../../agents/factory/run-agent.sh) puts this together and starts the agent. For another agent, change this file and the step that
installs it in `factory.yml`.
[`retrieve.sh`](../../agents/factory/retrieve.sh) looks for knowledge by keywords. That is enough for fifty files. Later it can ask a search
index, and nothing else changes.

### Where it runs

![The first job runs the model and cannot write. It hands over a patch. The second job can write, runs no model and no code of the patch, checks the gates again, and opens the pull request](../diagrams/agents-two-jobs.png)

The ticket is written by anybody, so assume that it contains orders for the agent. The agent finds no token, so there is nothing to
push with. The job that has the token does not run a model, and runs nothing that the agent wrote.

### The gates

[`gates.sh`](../../agents/factory/gates.sh) refuses a change that

- touches what measures it: specs, end-to-end tests, workflows, rules, the gates themselves
- switches a check off: a warning, a rule, a test
- has more than 400 lines, because nobody reads those with care
- is a spec with a point that does not say how it is checked

It runs in the first job, in the second one with the version from before the change, and on the pull request. `CODEOWNERS` says who
approves, and the ruleset of the main branch makes sure that somebody does. A person may change all of these files, in a pull request of
their own.

## Move lessons to the left

![Production finds a mistake after days, a review after hours, the gates after minutes, and the agent itself after seconds. Move each check inwards](../diagrams/agents-rings.png)

An agent often solves a ticket in a way that works and is still wrong here. An example: "Export the invoices every night." The agent
writes a timer in the process and saves a file on the disk. The tests are green. In production there are three copies in Kubernetes,
so the export runs three times, and each file disappears with its pod.

An experienced person sees this in ten seconds. The second half of their work is that nobody has to see it again:

![A comment in a review that would come again gets a place: a check if a program can see it, the skill if it is how we work, the knowledge base if it needs an explanation](../diagrams/agents-lesson.png)

In the example, a test with several copies is the check. Why there are several copies, and which function to use instead of a timer, is an
entry in the knowledge base: [`agents/templates/knowledge.md`](../../agents/templates/knowledge.md). Each entry has an owner, a date when it was last
confirmed, and the name of the check that belongs to it. Old knowledge is worse than none, because an agent follows it just as
faithfully.

## Try the skeleton

Use a repository for tests.

1. Copy the files:

   ```bash
   cp -R agents/factory my-project/factory
   cp -R agents/github/. my-project/.github/
   mkdir -p my-project/docs/specs my-project/docs/kb
   cp agents/templates/spec.md my-project/docs/specs/TEMPLATE.md
   cp agents/templates/knowledge.md my-project/docs/kb/TEMPLATE.md
   ```

2. Put the commands that build and test your project into `factory/check.sh`, and install what they need in `factory.yml`. Without this
   file the factory has nothing that measures, so it stops there.
3. Change the names in `.github/CODEOWNERS`, and the lists at the top of `factory/gates.sh`.
4. Create a GitHub App for the repository with **Contents** and **Pull requests** (read and write), and without **Workflows**. Save its client
   id as the variable `FACTORY_APP_CLIENT_ID` and its key as the secret `FACTORY_APP_PRIVATE_KEY`.
5. Save a key for the model with a spending limit as `FACTORY_ANTHROPIC_API_KEY`.
6. Set the rules of the main branch: a pull request, an approval, a review of the code owners, and the checks of your project and "Factory
   gates" as required. The app is not on the list of those who may bypass them.
7. Create the labels `factory:spec` and `factory:build`, write ten entries for the knowledge base, and start with a small ticket. Good ones
   are the things that every new colleague is told in the first month.

The gates, the scripts and the texts for the agent are tested here in a temporary repository, with a stand-in for the agent. The
workflows are checked by a linter. The whole way with a real app and a real model was not run here, and it needs your setup anyway.

## What your company has to decide

| Decision | Why it is open | Options |
|---|---|---|
| Which code may go to which model? | It depends on contracts and on the kind of data | A list of repositories, a model in your own cloud, one in your own data centre |
| Who may set a label? | Everybody with the triage role can start a run | Fewer people with that role, or a check of the name in the workflow |
| How many people approve? | GitHub does not let authors approve their own pull request. Here the author is an app, so the person who started the run could approve alone. | One approval of somebody else, two for some folders |
| Which kinds of change are allowed? | A text and a database migration are not the same risk | Start with one kind, and add the next when the numbers are good |
| How does the agent sign in to the model? | The agent runs tests, and tests are code. The key is taken out of their environment, and is still in the same job | A key with a limit, or better: a sign-in for one run (OIDC) through your cloud |
| What can the job reach? | The runners of GitHub can reach the whole internet | An own runner behind a proxy with a list, or a filter in the job |
| How does a comment get back to the agent? | A second run finds its branch, and stops | A person finishes it, a new ticket, or a workflow for a comment such as `/again` |
| Where is the knowledge? | Files are enough at first. They do not know who may read what. | Files, a wiki with an interface, a [search index](rag.md) |
| How many open pull requests? | The skeleton stops at 2 (`FACTORY_OPEN_PULL_REQUESTS`) | As many as the team reads on the same day |
| Which stations are missing? | There is no second agent that reviews, no release and no station for a plan | An agent that only comments, your existing [pipeline](../../pipeline) |
| One repository or many? | Copies drift apart | Workflows in a central repository that the others call with a fixed version, and knowledge in each one |
| Who looks after it? | Rules, skills and versions get old | A team with a name, as for every other product |

## Where to start

1. **One kind of change that has a check already:** a new version of a framework, old functions that have to go, a move to another language.
   The old behaviour is the spec, and its tests measure.
2. **Only better, never worse**, and the agent cannot touch the checks.
3. **Write the knowledge down** in one place, with owners.
4. **The pull request is the only way out**, with a name and a limit.
5. **Now the spec**, and with it new features.
6. **Measure for three months**, and compare with before: time from ticket to production, changes that broke something, changes that were
   taken back.
7. **Then the next kind of change.**

Not suitable: a product that nobody has an idea of yet, everything that cannot be undone, and everything where you cannot say what
measures it.

**What stays with people** is to understand what is needed, to hold the architecture together, and to answer for the result. A model can
do the work. Nobody can ask it next year why.

A smaller setup for one person or a small team, with skills for planning, building and reviewing on your own computer:
[claude-code-harness](https://github.com/NemesLaszlo/claude-code-harness). This repository uses it, see [`AGENTS.md`](../../AGENTS.md).
