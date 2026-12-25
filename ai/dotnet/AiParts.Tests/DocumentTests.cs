using System.ClientModel;
using System.ClientModel.Primitives;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using Azure.Core;
using Microsoft.Extensions.AI;
using Microsoft.Extensions.Logging.Abstractions;

namespace AiParts.Tests;

public class DocumentTests
{
    private static CancellationToken Cancel => TestContext.Current.CancellationToken;

    private sealed class Credential : TokenCredential
    {
        public override AccessToken GetToken(TokenRequestContext context, CancellationToken cancel) => new("token", DateTimeOffset.MaxValue);
        public override ValueTask<AccessToken> GetTokenAsync(TokenRequestContext context, CancellationToken cancel) => ValueTask.FromResult(GetToken(context, cancel));
    }

    private sealed class Rights(params string[] areas) : IDocumentRights
    {
        public Func<Hit, bool> May { get; init; } = _ => true;
        public Task<IReadOnlyCollection<string>> AreasAsync(string person, CancellationToken cancel) => Task.FromResult<IReadOnlyCollection<string>>(areas);
        public Task<IReadOnlyList<Hit>> AllowedAsync(string person, IReadOnlyList<Hit> hits, CancellationToken cancel) =>
            Task.FromResult<IReadOnlyList<Hit>>(hits.Where(May).ToList());
    }

    private static readonly string Long = new('x', 200);

    private static (int, string, string?) Hits(params string[] ids) => (200, JsonSerializer.Serialize(new
    {
        value = ids.Select(id => new { documentId = id, area = "shared", version = "1", title = $"Title {id}", chunk = Long }),
    }), null);

    private static async Task<SearchResult> AskAsync(FakeService service, IDocumentRights rights, bool ranker = true, double seconds = 15) =>
        await new DocumentSearch(Http, new SearchSettings
        {
            Endpoint = service.Address, Index = "documents-v1", Ranker = ranker, Longest = TimeSpan.FromSeconds(seconds),
        }, new Credential(), rights, NullLogger<DocumentSearch>.Instance).AskAsync("How long?", "anna", cancel: Cancel);

    private static readonly HttpClient Http = new();

    [Fact]
    public async Task Only_documents_that_the_database_allows_come_back()
    {
        using var service = new FakeService(Hits("a", "secret", "b"));
        var result = await AskAsync(service, new Rights("shared", "case-7") { May = hit => hit.DocumentId != "secret" });
        Assert.Equal(SearchState.Found, result.State);
        Assert.Equal([("D1", "a"), ("D2", "b")], result.Documents.Select(document => (document.Marker, document.DocumentId)));
        Assert.Equal("Bearer token", service.LastAuthorization);
        using var sent = JsonDocument.Parse(service.LastRequest);
        Assert.Equal("search.in(area, 'shared,case-7', ',')", sent.RootElement.GetProperty("filter").GetString());
        Assert.Equal("semantic", sent.RootElement.GetProperty("queryType").GetString());
    }

    [Fact]
    public async Task Nothing_and_failed_are_not_the_same()
    {
        using var empty = new FakeService(Hits());
        Assert.Equal(SearchState.Nothing, (await AskAsync(empty, new Rights("shared"), ranker: false)).State);
        Assert.DoesNotContain("semantic", empty.LastRequest);
        Assert.Equal(SearchState.Nothing, (await AskAsync(empty, new Rights())).State); // no rights, so there is no search
        Assert.Equal(1, empty.Requests);
        using var wrong = new FakeService((403, "{}", null));
        Assert.Equal(SearchState.Failed, (await AskAsync(wrong, new Rights("shared"))).State);
        using var silent = new FakeService((0, "", null));
        Assert.Equal(SearchState.Failed, (await AskAsync(silent, new Rights("shared"), seconds: 0.5)).State);
        using var broken = new FakeService(Hits("a"));
        var noDatabase = new Rights("shared") { May = _ => throw new TimeoutException() };
        Assert.Equal(SearchState.Failed, (await AskAsync(broken, noDatabase)).State);
    }

    [Fact]
    public async Task A_full_service_is_asked_once_more()
    {
        using var service = new FakeService((503, "{}", "0"), Hits("a"));
        Assert.Equal(SearchState.Found, (await AskAsync(service, new Rights("shared"))).State);
        using var full = new FakeService((503, "{}", "0"));
        Assert.Equal(SearchState.Failed, (await AskAsync(full, new Rights("shared"))).State);
        Assert.Equal((2, 2), (service.Requests, full.Requests));
    }

    [Fact]
    public async Task An_area_cannot_end_the_filter()
    {
        using var service = new FakeService(Hits("a"));
        Assert.Equal(SearchState.Failed, (await AskAsync(service, new Rights("a' or area ne 'b"))).State);
        Assert.Equal(0, service.Requests);
    }

    /// <summary>Refuses every group with the word "bad" in it.</summary>
    private sealed class Picky : IEmbeddingGenerator<string, Embedding<float>>
    {
        public List<int> Groups { get; } = [];

        public Task<GeneratedEmbeddings<Embedding<float>>> GenerateAsync(IEnumerable<string> values, EmbeddingGenerationOptions? options, CancellationToken cancel)
        {
            var texts = values.ToList();
            Groups.Add(texts.Count);
            if (texts.Contains("bad")) throw new ClientResultException("refused", new Refusal(400));
            if (texts.Contains("full")) throw new ClientResultException("full", new Refusal(429));
            return Task.FromResult(new GeneratedEmbeddings<Embedding<float>>(texts.Select(text => new Embedding<float>(new[] { float.Parse(text, System.Globalization.CultureInfo.InvariantCulture) }))));
        }

        public object? GetService(Type type, object? key) => null;
        public void Dispose() { }
    }

    private sealed class Refusal(int status) : PipelineResponse
    {
        public override int Status => status;
        public override string ReasonPhrase => "";
        public override Stream? ContentStream { get; set; }
        public override BinaryData Content => BinaryData.FromString("{}");
        protected override PipelineResponseHeaders HeadersCore => throw new NotSupportedException();
        public override BinaryData BufferContent(CancellationToken cancel = default) => Content;
        public override ValueTask<BinaryData> BufferContentAsync(CancellationToken cancel = default) => ValueTask.FromResult(Content);
        public override void Dispose() { }
    }

    [Fact]
    public async Task One_bad_text_does_not_stop_the_others()
    {
        var model = new Picky();
        var refused = new List<int>();
        var texts = Enumerable.Range(0, 10).Select(i => KeyValuePair.Create(i, i == 6 ? "bad" : $"{i}")).Append(KeyValuePair.Create(10, " "));
        var done = new Dictionary<int, float>();
        await foreach (var (key, vector) in EmbeddingBatches.CreateAsync(model, texts, (key, _) => refused.Add(key), group: 5, cancel: Cancel)) done[key] = vector.Span[0];
        Assert.Equal([0, 1, 2, 3, 4, 5, 7, 8, 9], done.Keys.Order());
        Assert.All(done, one => Assert.Equal(one.Key, one.Value));
        Assert.Equal([6], refused);
        Assert.Equal([5, 5, 2, 1, 1, 3], model.Groups);
    }

    [Fact]
    public async Task A_full_service_is_not_asked_with_smaller_groups()
    {
        var model = new Picky();
        await Assert.ThrowsAsync<ClientResultException>(async () =>
        {
            await foreach (var _ in EmbeddingBatches.CreateAsync(model, [KeyValuePair.Create(1, "1"), KeyValuePair.Create(2, "full")], cancel: Cancel)) { }
        });
        Assert.Equal([2], model.Groups);
        Assert.NotEqual(EmbeddingBatches.Hash("a", 3, "text"), EmbeddingBatches.Hash("b", 3, "text"));
    }

    [Fact]
    public async Task A_wrong_model_ends_after_a_few_calls()
    {
        var model = new Picky();
        await Assert.ThrowsAsync<ClientResultException>(async () =>
        {
            await foreach (var _ in EmbeddingBatches.CreateAsync(model, Enumerable.Range(0, 1000).Select(i => KeyValuePair.Create(i, "bad")), cancel: Cancel)) { }
        });
        Assert.InRange(model.Groups.Count, 3, 15);
    }

    private static MemoryStream Office(params (string Name, int Length)[] parts)
    {
        var stream = new MemoryStream();
        using (var archive = new ZipArchive(stream, ZipArchiveMode.Create, leaveOpen: true))
            foreach (var (name, length) in parts)
                using (var part = archive.CreateEntry(name).Open()) part.Write(new byte[length]);
        stream.Position = 0;
        return stream;
    }

    private static MemoryStream Bytes(string text) => new(Encoding.Latin1.GetBytes(text));

    [Fact]
    public void The_content_of_a_file_decides_and_not_its_name()
    {
        (string, int) types = ("[Content_Types].xml", 10);
        Assert.Null(FileCheck.Problem("Offer.PDF", Bytes("%PDF-1.7 ...")));
        Assert.Null(FileCheck.Problem("a.pdf", Bytes("\u00EF\u00BB\u00BF%PDF-1.4 ...")));
        Assert.Null(FileCheck.Problem("a.docx", Office(types, ("word/document.xml", 10))));
        Assert.Null(FileCheck.Problem("a.txt", Bytes("Stra\u00DFe"))); // an old encoding is fine
        Assert.Contains("not a PDF", FileCheck.Problem("a.pdf", Bytes("MZ program")));
        Assert.Contains("protected", FileCheck.Problem("a.pdf", Bytes("%PDF-1.7" + new string(' ', 81_910) + "/Encrypt 5 0 R"))); // on the border of two blocks
        Assert.Contains("password", FileCheck.Problem("a.xlsx", Bytes("\u00D0\u00CF\u0011\u00E0 more")));
        Assert.Contains("macros", FileCheck.Problem("a.docx", Office(types, ("word/vbaProject.bin", 10))));
        Assert.Contains("does not fit", FileCheck.Problem("a.docx", Office(types, ("xl/workbook.xml", 10))));
        Assert.Contains("damaged", FileCheck.Problem("a.docx", Bytes("PK\u0003\u0004 and nothing else")));
        Assert.Contains("not a text", FileCheck.Problem("a.csv", Bytes("a\0b")));
        Assert.Contains("ending", FileCheck.Problem("a.exe", Bytes("MZ")));
        Assert.Contains("empty", FileCheck.Problem("a.txt", new MemoryStream()));
        Assert.Contains("larger", FileCheck.Problem("a.txt", Bytes("12345"), new FileLimits(Bytes: 4)));
        Assert.Contains("unpacked", FileCheck.Problem("a.docx", Office(types, ("word/a.xml", 5_000_000)), new FileLimits(UnpackedBytes: 1_000_000)));
    }

    [Fact]
    public void The_upload_takes_what_the_indexer_reads()
    {
        using var indexer = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "indexer.json")));
        var read = indexer.RootElement.GetProperty("parameters").GetProperty("configuration").GetProperty("indexedFileNameExtensions").GetString()!;
        Assert.Equal(read.Split(',').Order(), FileCheck.Extensions.Order());
    }
}
