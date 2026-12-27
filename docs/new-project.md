# Start a new project

This page leads you from an idea to an application that people use. It has seven steps. Each one says what you do, why, and what you have
at the end of it.

**Is your application finished already?** Then you do not need this page. Read [Prepare your application](prepare-app.md), and then
[Deploy your first app](first-app.md).

![Seven steps: write down what done means, choose where it runs, build the smallest version that works, put it online, make it ready for users, let a pipeline do the updates, keep it healthy. AI features and coding agents can come in at step 3, and are optional](diagrams/new-project.png)

The most important idea is the order: **a very small version goes online early**, long before the application is finished. Everything that is
difficult about a server is then solved while nobody is waiting for you. After that, every new feature takes the same way, which you know already.

## 1 Write down what "done" means

**What you do:** fill in one page, before you write code. Copy [the template](../agents/templates/spec.md) into your project, or write your own. It
answers three questions:

- Who needs this, and what can they do afterwards that they cannot do today?
- How will you see that it works? One check for each point, such as "a user without the right gets an error".
- What does it *not* do? This one saves the most time.

**Why:** without it, "nearly finished" can last for months. If other people or coding agents help you, they need the same page.

Four more questions are cheap to answer now, and expensive later:

| Question | Why now |
|---|---|
| Who may use it, and how do they sign in? | It changes nearly every page of the application |
| Which data does it keep, and what happens when it is lost? | It decides which database and which backup you need |
| How long may it be down for an update? | Some seconds are easy. "Not at all" needs several servers |
| Is it for a company? | Names, certificates and an opening in the firewall can take weeks. [Ask for them today](production/company.md) |

**At the end you have:** one page that says when you are finished.

## 2 Choose where it will run

**What you do:** choose between a Linux server, a Windows server, Docker and Kubernetes. You do not need to install anything yet.

**Why:** you can change your mind later, but some things are easier to build when you know the answer.

| Your situation | Take |
|---|---|
| You are not sure | One Linux server with Docker |
| Your company has Windows servers with IIS | Windows with IIS |
| Your company has a Kubernetes cluster, and people who look after it | Kubernetes |
| It must never be down, also not for an update | Kubernetes, or several servers |

[Which way to run it](choosing.md) compares them in detail. [Plan the infrastructure](infrastructure.md) shows in pictures what stands around the application: database, sign-in, files, and the
difference between the network of a client and your own.

**At the end you have:** a decision, and you know which guide you will follow in step 4.

## 3 Build the smallest version that works

**What you do:** build one single thing that a user can do, from the screen to the database: one page, one button, one table. It does not
have to be useful yet.

**Why:** when this small version works, all parts of your application are connected, and it is something that you can put online. After that, you only
add to it.

**Prepare it for a server while it is small.** An application on a server needs six things that it does not need on your own computer. One of them is an
address, `/health`, that tells other programs whether it works. [Prepare your application](prepare-app.md) explains all six, with a complete example for
Node.js, Python, .NET and Java. In a small application, these are a few lines. In a finished one, you have to look for every place that
assumes it runs on your computer.

Put the code into Git from the first day, and the passwords never.

**At the end you have:** a small application on your own computer, and it passes [the list on that page](prepare-app.md#try-it-on-your-computer).

## 4 Put it online

**What you do:** follow one guide from top to bottom, with your small version. [Deploy your first app](first-app.md) leads you to the
right one. You need a server, and a name such as `app.example.com` that points to it.

There are [two ways](first-app.md#1-where-should-it-run-and-how-do-you-want-to-work), and both end with the same kind of service. For your first
server, go step by step.

**Why now, and not at the end:** the first deployment always brings surprises. Now they cost you an hour. A day before the start, they cost much more.

**At the end you have:** your small version on the internet or in your network, over HTTPS. It starts again by itself after a crash, and goes back
to the old version when an update does not work.

## 5 Make it ready for real users

**What you do:** the part that nobody sees, and that everybody misses when it is not there:

- [ ] The server gets its security updates by itself, and only the ports that you need are open.
- [ ] There is a backup every night, in another place, and you have restored it once.
- [ ] You get a message when the application is down.

The pages [Go live on Linux](by-hand/go-live-linux.md) and [Go live on Windows](by-hand/go-live-windows.md) lead you through it, and end with a check
that shows what is still missing. For Kubernetes, it is in
[the last three steps of its guide](by-hand/kubernetes.md#8-get-a-message-when-something-is-down).

**Why:** a server can break tonight. After this step, you hear about it before your users do, and you do not lose their data.

**At the end you have:** an application that you can show to its first users.

## 6 Let a pipeline do the updates

**What you do:** until now, you build and copy each version yourself. A **pipeline** does this for you. It is a service, such as GitHub Actions, that
runs your tests after every change, builds a version, and brings it to the server.

**Why:** it never forgets a step, and every version takes exactly the same way.

**You described the application in `service.conf`?** The scripts for the server are in [`pipeline/`](../pipeline), and
[Operations](operations.md#update) shows how to connect them. They accept only the number of a version, and no other command. So somebody who steals
the key of your pipeline cannot do what they want on your server.

**You went step by step?** These scripts need a `service.conf`, so do not take them. Let the pipeline do what you did yourself: copy the files of the
new version to the server, and run the script for the update in your guide over SSH, on Linux `update.sh`. When the new version does not answer, the
script goes back and ends with an error, which the pipeline shows. The key of this pipeline can do more on your server, so
[limit what it may do](by-hand/go-live-linux.md#when-this-is-not-enough). On Kubernetes, the pipeline runs [`deploy.sh`](by-hand/kubernetes.md), as
you do.

With one application and few updates, you can leave this step for later.

**At the end you have:** new versions go online with one click, or by themselves.

## 7 Keep it healthy

**What you do:** go through this list once a month. Put it into your calendar.

- [ ] The updates of the system arrive, and the packages of your application are up to date.
- [ ] The backup of last night is there. Every three months, restore one, and write down the date.
- [ ] The disk has space, and the certificate is valid for some weeks.
- [ ] What went wrong last month is written down, with what you changed so that it does not come back.

**At the end you have:** an application that still works next year. [Troubleshooting](troubleshooting.md) helps when it does not.

## Optional: AI features

Do you want the application to answer questions, summarize texts or read documents with the help of a model? Then read
[AI in an application](ai/README.md) before you build it. It helps you to decide where a model is a good idea and where ordinary code is better, and shows
which files you can copy. Add this after step 5, to an application that already runs. Give it a switch, so that you can turn it off without an update.

## Optional: coding agents

Do agents such as Claude Code or Codex write a part of your code? Then give them a file `AGENTS.md` from the start, with the commands that build and
test your project, and the rules that nobody can guess. Half a page is enough. [Coding agents](ai/coding-agents.md) shows how to go on from there.

## Files to start from

These examples are complete, and they run. Copy the one that is most like your application:

| Your application is | Copy | The guide for it |
|---|---|---|
| A program | [`examples/program`](../examples/program) | [Linux](linux.md), [Windows](windows.md) |
| A container | [`examples/docker`](../examples/docker) | [Docker](docker.md) |
| Several containers | [`examples/compose`](../examples/compose) | [Docker](docker.md) |
| A container with a database | [`examples/production`](../examples/production) | [Docker in production](production/docker.md) |
| A job that runs at a certain time | [`examples/job`](../examples/job) | [Scheduled jobs](scheduled-jobs.md) |
| Anything in Kubernetes | [`helm/examples`](../helm/examples) | [Kubernetes](kubernetes.md) |
