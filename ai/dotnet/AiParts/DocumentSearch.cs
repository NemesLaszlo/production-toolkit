using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Azure.Core;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace AiParts;

/// <summary>Where the index of ai/search is.</summary>
public sealed class SearchSettings
{
    /// <summary>https://NAME.search.windows.net</summary>
    public Uri? Endpoint { get; set; }
    public string? Index { get; set; }
    public SignIn SignIn { get; set; } = SignIn.ManagedIdentity;
    public string? ClientId { get; set; }

    /// <summary>The semantic ranker. Measure with `search.py measure` if it helps with your questions.</summary>
    public bool Ranker { get; set; } = true;

    /// <summary>For everything together: both attempts and the check in your database.</summary>
    public TimeSpan Longest { get; set; } = TimeSpan.FromSeconds(15);
}

/// <summary>One piece of a document, as the index has it.</summary>
public sealed record Hit(string DocumentId, string Area, string Version, string Title, [property: JsonPropertyName("chunk")] string Text);

/// <summary>Your database, which has the last word. The index is a copy, and a copy is always a little old.</summary>
public interface IDocumentRights
{
    /// <summary>The areas that this person may search in. They become the filter.</summary>
    Task<IReadOnlyCollection<string>> AreasAsync(string person, CancellationToken cancel);

    /// <summary>Those hits whose document still exists, may be seen by this person now, and has this version.</summary>
    Task<IReadOnlyList<Hit>> AllowedAsync(string person, IReadOnlyList<Hit> hits, CancellationToken cancel);
}

/// <summary>Failed is not the same as Nothing. Tell people which one it was.</summary>
public enum SearchState { Found, Nothing, Failed }

public sealed record SearchResult(SearchState State, IReadOnlyList<ContextDocument> Documents);

/// <summary>Finds the pieces of your documents that belong to a question, and only those that this person may see.</summary>
public sealed partial class DocumentSearch(HttpClient http, SearchSettings settings, TokenCredential credential, IDocumentRights rights, ILogger<DocumentSearch> logger)
{
    private const string Api = "2026-10-01";

    /// <summary>A search never throws an error, except when you cancel it: the answer can also be written without documents.</summary>
    public async Task<SearchResult> AskAsync(string question, string person, ContextLimits? limits = null, CancellationToken cancel = default)
    {
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        budget.CancelAfter(settings.Longest);
        try
        {
            var areas = await rights.AreasAsync(person, budget.Token);
            if (areas.Count == 0) return new SearchResult(SearchState.Nothing, []);
            var hits = await QueryAsync(PromptText.Clean(question, 4_000), Filter(areas), budget.Token);
            var allowed = hits.Count == 0 ? hits : await rights.AllowedAsync(person, hits, budget.Token);
            var documents = PromptContext.Pick(allowed.Select(hit => new Chunk(hit.DocumentId, hit.Title, hit.Text)), limits);
            return new SearchResult(documents.Count == 0 ? SearchState.Nothing : SearchState.Found, documents);
        }
        catch (Exception error) when (!cancel.IsCancellationRequested)
        {
            SearchFailed(error);
            return new SearchResult(SearchState.Failed, []);
        }
    }

    /// <summary>The program writes the filter. An area with a character that could end it is a mistake in the program.</summary>
    private static string Filter(IReadOnlyCollection<string> areas) =>
        areas.FirstOrDefault(area => !SimpleName().IsMatch(area)) is { } wrong
            ? throw new ArgumentException($"The area '{wrong}' has other characters than letters, digits, - and _.")
            : $"search.in(area, '{string.Join(',', areas)}', ',')";

    private async Task<IReadOnlyList<Hit>> QueryAsync(string question, string filter, CancellationToken cancel)
    {
        var body = new Dictionary<string, object>
        {
            ["search"] = question,
            ["vectorQueries"] = new[] { new { kind = "text", text = question, fields = "vector", k = 50 } },
            ["filter"] = filter,
            ["vectorFilterMode"] = "preFilter",
            ["select"] = "documentId,area,version,title,chunk",
            ["top"] = 30, // more than the prompt gets, because some are dropped on the way
        };
        if (settings.Ranker) (body["queryType"], body["semanticConfiguration"]) = ("semantic", "default");

        for (var attempt = 1; ; attempt++)
        {
            var token = await credential.GetTokenAsync(new TokenRequestContext(["https://search.azure.com/.default"]), cancel);
            using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(settings.Endpoint!, $"/indexes/{settings.Index}/docs/search?api-version={Api}"))
            {
                Content = JsonContent.Create(body),
                Headers = { Authorization = new AuthenticationHeaderValue("Bearer", token.Token) },
            };
            using var response = await http.SendAsync(request, cancel);
            if (attempt == 1 && (response.StatusCode is HttpStatusCode.TooManyRequests or HttpStatusCode.ServiceUnavailable))
            {
                var after = response.Headers.RetryAfter;
                var wait = after?.Delta ?? after?.Date - DateTimeOffset.UtcNow ?? TimeSpan.FromSeconds(1);
                await Task.Delay(wait > TimeSpan.Zero ? wait : TimeSpan.Zero, cancel);
                continue;
            }
            if (!response.IsSuccessStatusCode)
            {
                var reason = await response.Content.ReadAsStringAsync(cancel);
                throw new HttpRequestException($"The search answered {(int)response.StatusCode}: {reason[..Math.Min(reason.Length, 500)]}", null, response.StatusCode);
            }
            return (await response.Content.ReadFromJsonAsync<Page>(cancel))?.Value ?? [];
        }
    }

    private sealed record Page(IReadOnlyList<Hit> Value);

    [LoggerMessage(Level = LogLevel.Error, Message = "The search in the documents failed. Answers have no sources until it works again")]
    private partial void SearchFailed(Exception error);

    [GeneratedRegex("^[A-Za-z0-9_-]{1,64}$")]
    private static partial Regex SimpleName();
}

public static class SearchSetup
{
    /// <summary>Needs an IDocumentRights in the services. A wrong setting stops the start.</summary>
    public static IServiceCollection AddDocumentSearch(this IServiceCollection services, IConfigurationSection section)
    {
        var settings = new SearchSettings();
        section.Bind(settings, options => options.ErrorOnUnknownConfiguration = true);
        if (settings.Endpoint is not { IsAbsoluteUri: true }) throw new InvalidOperationException($"The setting {section.Path}:Endpoint is not a full address.");
        if (settings.Endpoint is { Scheme: not "https", IsLoopback: false }) throw new InvalidOperationException($"The setting {section.Path}:Endpoint needs https, or everybody on the way can read the sign-in.");
        if (string.IsNullOrWhiteSpace(settings.Index)) throw new InvalidOperationException($"The setting {section.Path}:Index is missing.");
        if (settings.Longest < TimeSpan.FromSeconds(1) || settings.Longest > TimeSpan.FromMinutes(2))
            throw new InvalidOperationException($"The setting {section.Path}:Longest has to be between 1 second and 2 minutes, such as 00:00:15.");
        var credential = AiSetup.Identity(settings.SignIn, settings.ClientId);
        var http = new HttpClient(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5) });
        return services.AddScoped(provider => new DocumentSearch(http, settings, credential,
            provider.GetRequiredService<IDocumentRights>(), provider.GetRequiredService<ILogger<DocumentSearch>>()));
    }
}
