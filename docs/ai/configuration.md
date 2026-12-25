# Services and models in the settings

The code asks for "writer" or "search". Which service that is, which model, and how the application signs in, is in the settings. So a
new model, another provider or another region is a change of a file, and not of the code.

![Services have an address and a way to sign in. Models have a name of your own and point to a service. A feature asks for the name](../diagrams/ai-settings.png)

[`AiSetup.cs`](../../ai/dotnet/AiParts/AiSetup.cs) reads them, and [`ai/dotnet/Example`](../../ai/dotnet/Example) is a small application
that uses them.

```json
{
  "Ai": {
    "Services": {
      "azure": { "Endpoint": "https://my-openai.openai.azure.com/openai/v1/", "SignIn": "ManagedIdentity" }
    },
    "Chat": {
      "writer": { "Service": "azure", "Model": "my-deployment" },
      "sorter": { "Service": "azure", "Model": "my-small-deployment" }
    },
    "Embeddings": {
      "search": { "Service": "azure", "Model": "my-embeddings", "Dimensions": 1536 }
    }
  }
}
```

```csharp
builder.Services.AddAi(builder.Configuration.GetSection("Ai"));

app.MapPost("/summary", (Mail mail, [FromKeyedServices("writer")] IChatClient model) => ...);
```

In the code, the name has small letters only. Name a model after its work and not after the model: "writer" is still true when the model is a new one next year.

## Which address

| Service | `Endpoint` | `SignIn` | `Model` |
|---|---|---|---|
| Azure OpenAI and Microsoft Foundry | `https://NAME.openai.azure.com/openai/v1/` | `ManagedIdentity` | the name of the deployment |
| OpenAI | `https://api.openai.com/v1/` | `Key` | the name of the model |
| Ollama on your own server | `http://localhost:11434/v1/` | `None` | the name of the model |
| Another server with the API of OpenAI, such as vLLM | its address with `/v1/` | `Key` or `None` | see its manual |

Not every server and every model can answer in the form of a JSON schema, and `ModelCall.cs` needs that. Try it with one call first.

**A provider with a client of its own**, such as Anthropic: use its package for `Microsoft.Extensions.AI`, register its `IChatClient`
under the same name, and add its errors to `Classify` in `ModelCall.cs`. The features do not notice.

```csharp
builder.Services.AddKeyedSingleton<IChatClient>("writer", theirClient);
```

## Which sign-in

| `SignIn` | Where | Needs |
|---|---|---|
| `ManagedIdentity` | A server or an app in Azure | The role [Cognitive Services OpenAI User](model-calls.md#signing-in-without-a-key). `ClientId` only for an identity that you created yourself |
| `WorkloadIdentity` | A pod in Kubernetes | A service account that is connected to an identity in Azure |
| `AzureCli` | Your own computer | `az login` |
| `Key` | Everywhere else | A key, a plan to replace it, and an address with `https` |
| `None` | A server of your own that does not ask | A network that only your application can reach |

> Tested here with a small server that answers like the service, with a key. The three ways to sign in to Azure were not tried against
> a real one: make one call on your server before you rely on it.

## Another value for each environment

.NET reads the settings in this order, and the last one wins: `appsettings.json`, `appsettings.ENVIRONMENT.json`, user secrets (only in
`Development`), environment variables, the command line. Two underscores in a variable stand for one level.
Services and models are read once, at the start: restart the application after a change.

```bash
# On the server, in the file that ENV_FILE of service.conf names, or in a Secret of Kubernetes
Ai__Services__azure__Endpoint=https://my-openai-prod.openai.azure.com/openai/v1/
Ai__Chat__writer__Model=my-new-deployment

# A key on your own computer. It is saved in your profile, and not in the repository
dotnet user-secrets set "Ai:Services:openai:Key" "..." --project ai/dotnet/Example
```

A key is never in `appsettings.json`. That file is in the repository.

**A wrong setting stops the start.** A typing error in a name, a model without a service or a missing key is an error with the name of the
setting in it. Otherwise the first user finds it. Only the service itself can say if the name of a model is right, so make one call after
every deployment.

## What is not in the settings

- **The prompt, the temperature and the longest answer** belong into the code, next to each other. Test them together, and a change of one
  is a new version (`summary-v2`).
- **The number of dimensions** is there, but it belongs to your index. Another number needs a [new index](rag.md#into-the-index).

## A switch and a limit

Every feature has a switch, and it works without a new version. In the example it is `Features:Summary`. A file is read again while the
application runs, an environment variable only when it starts.

The example also stops one person after 20 calls in a minute. It has no sign-in, so there everybody is the same person: add yours. ASP.NET Core counts this in the memory of each copy: enough against a script
that runs wild. A limit that has to be exact, such as an amount of money for each customer, is counted in the database.

## The other settings

| Section | Class | What |
|---|---|---|
| `Jobs` | `JobSettings` | `Workers` (2), `Paused`, `Poll` (`00:00:02`), `Heartbeat` (`00:00:10`) for the [job worker](model-calls.md#longer-than-a-few-seconds-a-job) |
| `Search` | `SearchSettings` | `Endpoint`, `Index`, `SignIn`, `ClientId`, `Ranker`, `Longest` (`00:00:15`) for the [search](rag.md#a-question) |

Write a time with colons. In .NET, `"10"` alone means ten days.
