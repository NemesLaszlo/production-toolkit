using System.Text.Json;
using Microsoft.Extensions.AI;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace AiParts.Tests;

public class SetupTests
{
    public sealed record Answer(string Title);

    private static Dictionary<string, string?> Good(string endpoint = "http://127.0.0.1:1/v1/") => new()
    {
        ["Ai:Services:local:Endpoint"] = endpoint,
        ["Ai:Services:local:Key"] = "secret-key",
        ["Ai:Chat:writer:Service"] = "local",
        ["Ai:Chat:writer:Model"] = "my-model",
        ["Ai:Embeddings:search:Service"] = "local",
        ["Ai:Embeddings:search:Model"] = "my-vectors",
        ["Ai:Embeddings:search:Dimensions"] = "3",
    };

    private static ServiceProvider Build(params Dictionary<string, string?>[] settings)
    {
        var builder = new ConfigurationBuilder();
        foreach (var one in settings) builder.AddInMemoryCollection(one);
        return new ServiceCollection().AddAi(builder.Build().GetSection("Ai")).BuildServiceProvider();
    }

    [Fact]
    public async Task The_model_the_address_and_the_key_come_from_the_settings()
    {
        using var service = new FakeService(FakeService.Reply("""{"title":"Hello"}"""));
        // The second source is a variable on the server, in capital letters. It wins.
        await using var provider = Build(Good(service.Address.ToString()), new() { ["Ai:Services:LOCAL:Key"] = "key-of-the-server", ["AI:CHAT:WRITER:MODEL"] = "model-of-the-server" });
        var model = provider.GetRequiredKeyedService<IChatClient>("writer");
        var answer = await ModelCall.AskAsync<Answer>(model, "title-v1", "s", "d", CallBudget.Request, cancel: TestContext.Current.CancellationToken);
        Assert.Equal("Hello", answer.Title);
        Assert.Contains("\"model\":\"model-of-the-server\"", service.LastRequest);
        Assert.Equal("Bearer key-of-the-server", service.LastAuthorization);
    }

    [Fact]
    public async Task Embeddings_come_from_the_settings_too()
    {
        var vector = Convert.ToBase64String(new float[] { 1, 2, 3 }.SelectMany(BitConverter.GetBytes).ToArray());
        using var service = new FakeService((200, JsonSerializer.Serialize(new
        {
            @object = "list", model = "my-vectors",
            data = new[] { new { @object = "embedding", index = 0, embedding = vector } },
            usage = new { prompt_tokens = 1, total_tokens = 1 },
        }), null));
        await using var provider = Build(Good(service.Address.ToString()));
        var found = await provider.GetRequiredKeyedService<IEmbeddingGenerator<string, Embedding<float>>>("search")
            .GenerateVectorAsync("hello", cancellationToken: TestContext.Current.CancellationToken);
        Assert.Equal([1, 2, 3], found.ToArray());
        Assert.Contains("\"dimensions\":3", service.LastRequest);
    }

    [Theory]
    [InlineData("Ai:Chat:writer:Service", "azure", "Ai:Chat:writer:Service is 'azure'")]
    [InlineData("Ai:Chat:writer:Model", "", "Ai:Chat:writer:Model is missing")]
    [InlineData("Ai:Services:local:Key", "", "Ai__Services__local__Key")]
    [InlineData("Ai:Services:local:SignIn", "AzureCli", "needs https", "http://models.example.com/v1/")]
    [InlineData("Ai:Services:local:SignIn", "Key", "needs https", "http://models.example.com/v1/")]
    [InlineData("Ai:Services:local:Endpoint", "api.example.com", "Ai:Services:local:Endpoint is not a full address")]
    [InlineData("Ai:Embeddings:search:Dimensions", "0", "Ai:Embeddings:search:Dimensions is missing")]
    [InlineData("Ai:Chat:writer:Modle", "x", "Modle")]
    public void A_wrong_setting_stops_the_start_and_names_itself(string key, string value, string message, string address = "http://127.0.0.1:1/v1/")
    {
        var error = Assert.Throws<InvalidOperationException>(() => Build(Good(address), new() { [key] = value }));
        Assert.Contains(message, error.ToString());
        Assert.DoesNotContain("secret-key", error.ToString());
    }

    [Fact]
    public async Task A_server_of_your_own_needs_no_key()
    {
        await using var provider = Build(Good("http://models:11434/v1/"), new() { ["Ai:Services:local:SignIn"] = "None", ["Ai:Services:local:Key"] = null });
        Assert.NotNull(provider.GetRequiredKeyedService<IChatClient>("writer"));
    }

    [Theory]
    [InlineData("Production")]
    [InlineData("Development")]
    public void The_settings_of_the_example_are_right(string environment)
    {
        var folder = Path.Combine(AppContext.BaseDirectory, "ExampleSettings");
        var settings = new ConfigurationBuilder()
            .AddJsonFile(Path.Combine(folder, "appsettings.json"))
            .AddJsonFile(Path.Combine(folder, $"appsettings.{environment}.json"), optional: true)
            .Build();
        using var provider = new ServiceCollection().AddAi(settings.GetSection("Ai")).BuildServiceProvider();
        Assert.NotNull(provider.GetKeyedService<IChatClient>("writer"));
    }
}
