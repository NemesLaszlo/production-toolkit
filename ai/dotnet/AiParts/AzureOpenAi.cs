using System.ClientModel.Primitives;
using Azure.Core;
using Azure.Identity;
using Microsoft.Extensions.AI;
using OpenAI;

namespace AiParts;

/// <summary>Azure OpenAI without a key: the identity of the server or of the person at the computer is used.</summary>
public sealed class AzureOpenAi
{
    private readonly OpenAIClient _client;

    /// <param name="endpoint">https://NAME.openai.azure.com</param>
    /// <param name="credential">On a server a <see cref="ManagedIdentityCredential"/>, on your computer an <see cref="AzureCliCredential"/>.</param>
    public AzureOpenAi(Uri endpoint, TokenCredential credential) => _client = new OpenAIClient(
        new BearerTokenPolicy(credential, "https://ai.azure.com/.default"),
        new OpenAIClientOptions
        {
            Endpoint = new Uri(endpoint, "/openai/v1/"),
            RetryPolicy = new ClientRetryPolicy(0), // ModelCall retries. Otherwise 4 attempts become 16.
        });

    public IChatClient Chat(string deployment) => _client.GetChatClient(deployment).AsIChatClient();

    public IEmbeddingGenerator<string, Embedding<float>> Embeddings(string deployment, int dimensions) =>
        _client.GetEmbeddingClient(deployment).AsIEmbeddingGenerator(dimensions);
}
