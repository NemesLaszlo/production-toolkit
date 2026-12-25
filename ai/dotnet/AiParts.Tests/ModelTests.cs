using System.ClientModel;
using System.ClientModel.Primitives;
using System.Net;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.AI;
using OpenAI;

namespace AiParts.Tests;

public class ModelTests
{
    public sealed record Answer(string Title, int Points);

    private const string Good = """{"title":"Hello","points":7}""";
    private static readonly CallBudget Quick = new(4, TimeSpan.FromSeconds(20));

    [Fact]
    public async Task An_answer_has_the_type_that_was_asked_for_and_is_logged()
    {
        using var service = new FakeService(Reply(Good));
        CallRecord? record = null;
        var answer = await Ask(service, log: r => record = r);
        Assert.Equal(new Answer("Hello", 7), answer);
        Assert.Equal(("title-v1", 1, 11L, 5L, null), (record!.Step, record.Attempts, record.InputTokens, record.OutputTokens, record.Problem));
        Assert.Contains("json_schema", service.LastRequest);
    }

    [Fact]
    public async Task It_waits_as_long_as_the_service_says_and_asks_again()
    {
        using var service = new FakeService((429, "{}", "1"), (503, "{}", "0"), Reply(Good));
        CallRecord? record = null;
        await Ask(service, log: r => record = r);
        Assert.Equal((3, 3), (service.Requests, record!.Attempts));
        Assert.InRange(record.Time.TotalSeconds, 0.9, 10);
    }

    [Fact]
    public async Task With_somebody_waiting_there_is_one_attempt()
    {
        using var service = new FakeService((429, "{}", "0"));
        await Fails(CallProblem.Unavailable, service, budget: CallBudget.Request);
        Assert.Equal(1, service.Requests);
    }

    [Fact]
    public async Task It_does_not_wait_longer_than_its_budget()
    {
        using var service = new FakeService((429, "{}", "3600"));
        await Fails(CallProblem.Unavailable, service);
        Assert.Equal(1, service.Requests);
    }

    [Theory]
    [InlineData(401)]
    [InlineData(403)]
    [InlineData(404)]
    public async Task A_wrong_setup_is_not_tried_again(int status)
    {
        using var service = new FakeService((status, "{}", null));
        await Fails(CallProblem.Setup, service);
        Assert.Equal(1, service.Requests);
    }

    [Fact]
    public async Task Every_form_of_a_refusal_is_recognised()
    {
        using var question = new FakeService((400, """{"error":{"code":"content_filter","message":"The prompt was filtered"}}""", null));
        await Fails(CallProblem.Refused, question);
        using var answer = new FakeService(Reply("", "content_filter"));
        await Fails(CallProblem.Refused, answer);
        using var policy = new FakeService((400, """{"error":{"code":"invalid_prompt","message":"Your prompt was flagged"}}""", null));
        await Fails(CallProblem.Refused, policy);
        using var words = new FakeService(Reply(null, refusal: "I cannot help with that."));
        await Fails(CallProblem.Refused, words);
        Assert.Equal((1, 1, 1, 1), (question.Requests, answer.Requests, policy.Requests, words.Requests));
    }

    [Fact]
    public async Task A_bad_answer_never_reaches_the_application()
    {
        using var half = new FakeService(Reply("""{"title":"He""", "length"));
        await Fails(CallProblem.BadAnswer, half);
        using var prose = new FakeService(Reply("Sure! Here is your title."));
        await Fails(CallProblem.BadAnswer, prose);
        using var rule = new FakeService(Reply(Good));
        await Fails(CallProblem.BadAnswer, rule, check: answer => answer.Points > 5 ? "Too many points." : null);
    }

    [Fact]
    public async Task A_silent_service_ends_with_the_budget_and_a_closed_tab_at_once()
    {
        using var silent = new FakeService((0, "", null));
        await Fails(CallProblem.Unavailable, silent, budget: new CallBudget(4, TimeSpan.FromSeconds(1)));
        using var closed = new CancellationTokenSource(200);
        CallRecord? record = null;
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            ModelCall.AskAsync<Answer>(silent.Client, "title-v1", "s", "d", Quick, log: r => record = r, cancel: closed.Token));
        Assert.Equal(CallProblem.Cancelled, record!.Problem);
    }

    [Fact]
    public async Task An_attempt_that_hangs_leaves_time_for_the_next_one()
    {
        using var service = new FakeService((0, "", null), Reply(Good));
        await Ask(service, budget: new CallBudget(2, TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(1)));
        Assert.Equal(2, service.Requests);
    }

    private static readonly CatalogueEntry[] Entries = [new("1", "Garden chair"), new("2", "Office chair"), new("3", "Desk lamp")];

    private static Catalogue NewCatalogue(FakeEmbeddings embeddings, Action<Exception>? onProblem = null) => new(Entries, new VectorIndex<string>(
        Entries.Select(entry => KeyValuePair.Create(entry.Id, (ReadOnlyMemory<float>)FakeEmbeddings.Vector(entry.Name)))), embeddings, onProblem);

    [Fact]
    public async Task A_name_from_the_model_becomes_a_real_entry_or_nothing()
    {
        var cancel = TestContext.Current.CancellationToken;
        var catalogue = NewCatalogue(new FakeEmbeddings());
        var shown = await catalogue.ShortlistAsync("a chair for the garden", 2, cancel);
        Assert.Equal(["1", "2"], shown.Select(entry => entry.Id));
        var resolved = await catalogue.ResolveAsync([
            new("2", "whatever"),
            new("3", "zzz"), // it exists, and was not on the list
            new(null, " desk LAMP "),
            new("99", "chair, garden"),
            new(null, "submarine"),
            new(null, null),
        ], shown, cancel: cancel);
        Assert.Equal(["2", null, "3", "1", null, null], resolved.Select(entry => entry?.Id));
    }

    [Fact]
    public void Only_entries_that_fit_into_the_prompt_count_as_shown()
    {
        var (prompt, shown) = Catalogue.ToPrompt(Entries, 32); // the first line has 17 characters, the second one too
        Assert.Equal("<list>\n1 | Garden chair\n</list>", prompt);
        Assert.Equal("1", Assert.Single(shown).Id);
    }

    [Fact]
    public async Task Without_vectors_the_names_are_compared()
    {
        var cancel = TestContext.Current.CancellationToken;
        var problems = new List<Exception>();
        var catalogue = NewCatalogue(new FakeEmbeddings { Broken = true }, problems.Add);
        var shown = await catalogue.ShortlistAsync("we need a desk lamp", 10, cancel);
        Assert.Equal("3", Assert.Single(shown).Id);
        var resolved = await catalogue.ResolveAsync([new("3", "lamp"), new(null, "Office chair"), new(null, "chair, garden")], shown, cancel: cancel);
        Assert.Equal(["3", "2", null], resolved.Select(entry => entry?.Id)); // the answer of the model is not lost
        Assert.Equal(2, problems.Count);
    }

    [Fact]
    public void Nearest_gives_the_same_as_a_slow_and_simple_search()
    {
        var random = new Random(1);
        float[] NewVector() => Enumerable.Range(0, 100).Select(_ => random.NextSingle() - 0.5f).ToArray();
        var all = Enumerable.Range(0, 500).ToDictionary(i => i, _ => (ReadOnlyMemory<float>)NewVector());
        var wanted = NewVector();
        double Cosine(ReadOnlySpan<float> a)
        {
            double dot = 0, lengthA = 0, lengthB = 0;
            for (var i = 0; i < a.Length; i++) (dot, lengthA, lengthB) = (dot + a[i] * wanted[i], lengthA + a[i] * a[i], lengthB + wanted[i] * wanted[i]);
            return dot / Math.Sqrt(lengthA * lengthB);
        }
        var nearest = new VectorIndex<int>(all).Nearest(wanted, 10);
        Assert.Equal(all.OrderByDescending(entry => Cosine(entry.Value.Span)).Take(10).Select(entry => entry.Key), nearest.Select(hit => hit.Key));
        Assert.Equal(Cosine(all[nearest[0].Key].Span), nearest[0].Similarity, 4);
        Assert.Throws<ArgumentException>(() => new VectorIndex<int>(all).Nearest([1, 2, 3], 1));
        Assert.Empty(new VectorIndex<int>([]).Nearest([1], 5));
    }

    private static Task<Answer> Ask(FakeService service, CallBudget? budget = null, Func<Answer, string?>? check = null, Action<CallRecord>? log = null) =>
        ModelCall.AskAsync(service.Client, "title-v1", "Give a title.", PromptText.Fence("text", "Hello", 100), budget ?? Quick, check, log,
            cancel: TestContext.Current.CancellationToken);

    private static async Task Fails(CallProblem expected, FakeService service, CallBudget? budget = null, Func<Answer, string?>? check = null)
    {
        CallRecord? record = null;
        var error = await Assert.ThrowsAsync<ModelCallException>(() => Ask(service, budget, check, r => record = r));
        Assert.Equal((expected, expected), (error.Problem, record!.Problem));
    }

    private static (int, string, string?) Reply(string? text, string finish = "stop", string? refusal = null) => (200, JsonSerializer.Serialize(new
    {
        id = "1", @object = "chat.completion", created = 1, model = "test-model",
        choices = new[] { new { index = 0, finish_reason = finish, message = new { role = "assistant", content = text, refusal } } },
        usage = new { prompt_tokens = 11, completion_tokens = 5, total_tokens = 16 },
    }), null);

    /// <summary>Counts words, so similar texts get similar vectors.</summary>
    private sealed class FakeEmbeddings : IEmbeddingGenerator<string, Embedding<float>>
    {
        private static readonly string[] Words = ["garden", "office", "chair", "desk", "lamp"];
        public bool Broken { get; init; }

        public static float[] Vector(string text) => Words.Select(word => text.Contains(word, StringComparison.OrdinalIgnoreCase) ? 1f : 0f).ToArray();

        public Task<GeneratedEmbeddings<Embedding<float>>> GenerateAsync(IEnumerable<string> values, EmbeddingGenerationOptions? options, CancellationToken cancel) =>
            Broken ? throw new HttpRequestException("no connection") : Task.FromResult(new GeneratedEmbeddings<Embedding<float>>(values.Select(value => new Embedding<float>(Vector(value)))));

        public object? GetService(Type type, object? key) => null;
        public void Dispose() { }
    }

    /// <summary>A real HTTP server on this computer that answers like the service, and the real client that talks to it.</summary>
    private sealed class FakeService : IDisposable
    {
        private readonly HttpListener _listener = new();

        public FakeService(params (int Status, string Body, string? RetryAfter)[] replies)
        {
            var port = FreePort();
            _listener.Prefixes.Add($"http://127.0.0.1:{port}/");
            _listener.Start();
            _ = Serve(replies);
            Client = new OpenAIClient(new ApiKeyCredential("test"), new OpenAIClientOptions
            {
                Endpoint = new Uri($"http://127.0.0.1:{port}/openai/v1/"), RetryPolicy = new ClientRetryPolicy(0),
            }).GetChatClient("test-model").AsIChatClient();
        }

        public IChatClient Client { get; }
        public int Requests { get; private set; }
        public string LastRequest { get; private set; } = "";

        private async Task Serve((int Status, string Body, string? RetryAfter)[] replies)
        {
            while (_listener.IsListening)
            {
                HttpListenerContext context;
                try { context = await _listener.GetContextAsync(); } catch (Exception) { return; }
                using (var reader = new StreamReader(context.Request.InputStream)) LastRequest = await reader.ReadToEndAsync();
                var (status, body, retryAfter) = replies[Math.Min(Requests++, replies.Length - 1)];
                if (status == 0) continue; // never answers
                context.Response.StatusCode = status;
                context.Response.ContentType = "application/json";
                if (retryAfter is not null) context.Response.Headers["Retry-After"] = retryAfter;
                context.Response.Close(Encoding.UTF8.GetBytes(body), true);
            }
        }

        private static int FreePort()
        {
            using var socket = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
            socket.Start();
            return ((IPEndPoint)socket.LocalEndpoint).Port;
        }

        public void Dispose()
        {
            _listener.Close();
            Client.Dispose();
        }
    }
}
