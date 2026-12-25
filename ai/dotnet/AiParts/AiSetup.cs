using System.ClientModel;
using System.ClientModel.Primitives;
using Azure.Core;
using Azure.Identity;
using Microsoft.Extensions.AI;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using OpenAI;

namespace AiParts;

/// <summary>How the application proves who it is. Only Key needs a secret. None is for a server of your own that does not ask.</summary>
public enum SignIn { Key, ManagedIdentity, WorkloadIdentity, AzureCli, None }

/// <summary>A place where models run: Azure OpenAI, OpenAI, or any server that understands the API of OpenAI.</summary>
public sealed class AiService
{
    /// <summary>With the version at the end: https://NAME.openai.azure.com/openai/v1/, https://api.openai.com/v1/, http://localhost:11434/v1/</summary>
    public Uri? Endpoint { get; set; }

    public SignIn SignIn { get; set; }

    /// <summary>Never in a file of the repository. Ai__Services__NAME__Key as a variable, or a secret store.</summary>
    public string? Key { get; set; }

    /// <summary>Only for an identity that you created yourself, and not for the one that belongs to the server.</summary>
    public string? ClientId { get; set; }
}

/// <summary>Service is a name from Services. Model is the name of the model there, in Azure the name of the deployment.</summary>
public sealed class ChatModel
{
    public string? Service { get; set; }
    public string? Model { get; set; }
}

public sealed class EmbeddingModel
{
    public string? Service { get; set; }
    public string? Model { get; set; }
    public int Dimensions { get; set; }
}

public sealed class AiSettings
{
    public Dictionary<string, AiService> Services { get; } = new(StringComparer.OrdinalIgnoreCase);
    public Dictionary<string, ChatModel> Chat { get; } = [];
    public Dictionary<string, EmbeddingModel> Embeddings { get; } = [];
}

/// <summary>Services and models come from the settings. The code only knows names such as "writer", so a model is changed without a new version.</summary>
public static class AiSetup
{
    /// <summary>
    /// Registers an IChatClient for each name in Chat, and an IEmbeddingGenerator for each name in Embeddings. Ask for one with
    /// [FromKeyedServices("writer")] IChatClient model. A wrong setting stops the start, and does not wait for the first user.
    /// </summary>
    public static IServiceCollection AddAi(this IServiceCollection services, IConfiguration section)
    {
        var settings = new AiSettings();
        section.Bind(settings, options => options.ErrorOnUnknownConfiguration = true); // a typing error is an error
        foreach (var (name, chat) in settings.Chat)
        {
            // ModelCall has the time limits and the attempts. With the ones of the client, 4 attempts become 16.
            var client = Client(settings, $"Chat:{name}", chat.Service, chat.Model,
                new OpenAIClientOptions { RetryPolicy = new ClientRetryPolicy(0), NetworkTimeout = TimeSpan.FromMinutes(10) });
            services.AddKeyedSingleton(Name(name), client.GetChatClient(chat.Model).AsIChatClient());
        }
        foreach (var (name, embedding) in settings.Embeddings)
        {
            if (embedding.Dimensions <= 0) throw Wrong($"Embeddings:{name}:Dimensions", "is missing. It has to be the same number as in your index");
            var client = Client(settings, $"Embeddings:{name}", embedding.Service, embedding.Model,
                new OpenAIClientOptions { NetworkTimeout = TimeSpan.FromSeconds(30) });
            services.AddKeyedSingleton(Name(name), client.GetEmbeddingClient(embedding.Model).AsIEmbeddingGenerator(embedding.Dimensions));
        }
        return services;
    }

    /// <summary>A variable such as AI__CHAT__WRITER__MODEL changes the letters of the name. In the code it is always "writer".</summary>
    private static string Name(string name) => name.ToLowerInvariant();

    /// <summary>For other services of Azure, such as the search.</summary>
    public static TokenCredential Identity(SignIn signIn, string? clientId = null) => signIn switch
    {
        SignIn.ManagedIdentity => new ManagedIdentityCredential(string.IsNullOrEmpty(clientId)
            ? ManagedIdentityId.SystemAssigned : ManagedIdentityId.FromUserAssignedClientId(clientId)),
        SignIn.WorkloadIdentity => new WorkloadIdentityCredential(), // a pod in Kubernetes
        SignIn.AzureCli => new AzureCliCredential(), // your own computer, after `az login`
        _ => throw new ArgumentException("Key and None are no identity.", nameof(signIn)),
    };

    private static OpenAIClient Client(AiSettings settings, string path, string? name, string? model, OpenAIClientOptions options)
    {
        if (string.IsNullOrWhiteSpace(model)) throw Wrong($"{path}:Model", "is missing");
        if (name is null || !settings.Services.TryGetValue(name, out var service)) throw Wrong($"{path}:Service", $"is '{name}', and Ai:Services has no such name");
        if (service.Endpoint is not { IsAbsoluteUri: true }) throw Wrong($"Services:{name}:Endpoint", "is not a full address");
        if (service.Endpoint is { Scheme: not "https", IsLoopback: false } && service.SignIn != SignIn.None)
            throw Wrong($"Services:{name}:Endpoint", "needs https, or everybody on the way can read the sign-in");
        options.Endpoint = service.Endpoint;
        if (service.SignIn == SignIn.None) return new OpenAIClient(new ApiKeyCredential("none"), options); // the client wants a word
        if (service.SignIn != SignIn.Key)
            return new OpenAIClient(new BearerTokenPolicy(Identity(service.SignIn, service.ClientId), "https://ai.azure.com/.default"), options);
        if (string.IsNullOrWhiteSpace(service.Key))
            throw Wrong($"Services:{name}:Key", $"is missing. Set the variable Ai__Services__{name}__Key, or another SignIn");
        return new OpenAIClient(new ApiKeyCredential(service.Key), options);
    }

    private static InvalidOperationException Wrong(string path, string problem) => new($"The setting Ai:{path} {problem}.");
}
