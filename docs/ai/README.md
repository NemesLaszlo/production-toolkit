# AI in an application

How to put a language model into a real application, so that people can trust the result and you can run it for years. The
guides explain the way, and [`ai/`](../../ai) has the parts to copy, with tests.

![Decide in code what code can decide. An answer from your own documents is RAG, a choice from a long list is matching, several steps with people between them are a document workflow. Everything else is one call to a model with a fixed form of answer](../diagrams/ai-choose.png)

Most features are the last box: one call, one narrow question. Start there. The others cost more to build and to run.

## The one pattern behind everything

![The program prepares the data, the model answers one narrow question in a fixed form, the program checks the answer, and a person accepts it](../diagrams/ai-step.png)

1. **Code decides what code can decide.** Rights, sums, dates, status, the order of the steps. A model is slow, costs money and
   is sometimes wrong. A rule is none of these.
2. **The model gets the narrow part that is left:** understand this text, choose from this list, write this paragraph.
3. **The program checks what comes back** wherever it can look for itself. Does this id exist? Is this quote in the document?
4. **A person answers for the result** before it leaves the application, or changes something that is hard to undo.
5. **The feature can be switched off** without a new version, and the application still works. A model has bad days, prices
   change, and a customer may not want it.

## Which guide

| You want to | Guide | Parts to copy |
|---|---|---|
| Choose services, models and keys in the settings | [Services and models](configuration.md) | `AiSetup.cs` |
| Ask a model, right away or in the background | [Calling a model](model-calls.md) | `ModelCall.cs`, `JobTable.cs`, `JobWorker.cs`, [`ai/jobs`](../../ai/jobs) |
| Answer from your own documents, with sources | [RAG with Azure AI Search](rag.md) | [`ai/search`](../../ai/search), `FileCheck.cs`, `DocumentSearch.cs`, `PromptContext.cs`, `Citations.cs` |
| Find skills in a CV, products in a mail, people for a project | [Matching](matching.md) | `EmbeddingBatches.cs`, `Catalogue.cs`, `VectorIndex.cs`, `ScoreCheck.cs` |
| Work on a request over days, with drafts and approvals | [Document workflows](documents.md) | `Section.cs` |
| Let a model read text from outside | [Safety](safety.md) | `PromptText.cs` |
| Know if it is good, and if it stays good | [Quality](quality.md) | `search.py measure`, the tests |
| Let agents write code in your repository | [Coding agents](coding-agents.md) | [`agents/`](../../agents) |

The C# files are in [`ai/dotnet/AiParts`](../../ai/dotnet/AiParts). They are short. Copy what you need into your project, change the
namespace, and make it yours. It is no package on purpose: your next feature will want to change it.

[`ai/dotnet/Example`](../../ai/dotnet/Example) is a small web application that uses them together: settings, one call while somebody waits,
the same as a job, a switch and a limit for each person. Start with a copy of it, or look up how the parts are connected.

| File | Needs |
|---|---|
| `PromptText.cs`, `Section.cs`, `ScoreCheck.cs`, `VectorIndex.cs`, `FileCheck.cs` | nothing |
| `PromptContext.cs` | `PromptText.cs` |
| `Citations.cs` | `PromptContext.cs`, `PromptText.cs` |
| `Catalogue.cs` | `PromptText.cs`, `VectorIndex.cs` and the package `Microsoft.Extensions.AI` |
| `ModelCall.cs` | the package `Microsoft.Extensions.AI.OpenAI`, because it knows the errors of this client |
| `AiSetup.cs` | the packages `Microsoft.Extensions.AI.OpenAI`, `Azure.Identity` and `Microsoft.Extensions.Configuration.Binder` |
| `EmbeddingBatches.cs` | `PromptText.cs` and the package `Microsoft.Extensions.AI.OpenAI` |
| `JobTable.cs` | a file of [`ai/jobs`](../../ai/jobs), and the ADO.NET package of your database: `Npgsql` or `Microsoft.Data.SqlClient` |
| `JobWorker.cs` | `JobTable.cs`, `ModelCall.cs`, and the line `EmbeddedResource` of [`AiParts.csproj`](../../ai/dotnet/AiParts/AiParts.csproj), which puts the statements into your program. Change its path, and keep `LogicalName` |
| `DocumentSearch.cs` | `PromptContext.cs`, `AiSetup.cs` |

`JobWorker.cs`, `DocumentSearch.cs` and `AiSetup.cs` also use `Microsoft.Extensions.Hosting`. ASP.NET Core has it already.

The ideas do not depend on C# or Azure. `Microsoft.Extensions.AI` has one interface for the models of all providers, so only
`AiSetup.cs` and `DocumentSearch.cs` know Azure. A provider with another client library also needs its errors in `Classify` in `ModelCall.cs`.

## Before you start

- [ ] What do people do today, and what gets better? How will you see that it did?
- [ ] What happens when the answer is wrong, and who notices?
- [ ] Which data goes to the model? Are you allowed to send it there, and in which country is it processed?
- [ ] Twenty real examples with the results that you expect. Without them nobody can say if a change made it better.
- [ ] What may it cost in a month? Set an alert on that amount on the first day.
