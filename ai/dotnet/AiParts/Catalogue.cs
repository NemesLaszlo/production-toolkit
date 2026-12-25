using System.Text;
using Microsoft.Extensions.AI;

namespace AiParts;

/// <summary>An entry of a list that is too long for a prompt: products, skills, categories, cost centres.</summary>
public sealed record CatalogueEntry(string Id, string Name);

/// <summary>What the model gave: the id when it chose from the list, and the name.</summary>
public sealed record Suggestion(string? Id, string? Name);

/// <summary>
/// The model gets a short list of candidates, and its answer is brought back to a real entry. It can suggest a name. Which
/// entry that is, or that there is none, is decided here.
/// </summary>
/// <param name="entries">All entries.</param>
/// <param name="vectors">One vector for each entry, by its id.</param>
/// <param name="embeddings">The model that made these vectors.</param>
/// <param name="onProblem">Gets the error when there are no vectors for a text. Log it: the results are worse until somebody repairs it.</param>
public sealed class Catalogue(
    IReadOnlyCollection<CatalogueEntry> entries, VectorIndex<string> vectors, IEmbeddingGenerator<string, Embedding<float>> embeddings,
    Action<Exception>? onProblem = null)
{
    /// <summary>No setting can put more into a prompt than this.</summary>
    public const int LongestShortlist = 300;

    /// <summary>Models for embeddings have a limit too. Put the part that matters most first.</summary>
    private const int LongestQuery = 8_000;

    private readonly Dictionary<string, CatalogueEntry> _byId = entries.ToDictionary(entry => entry.Id);
    private readonly ILookup<string, CatalogueEntry> _byName = entries.ToLookup(entry => entry.Name, StringComparer.OrdinalIgnoreCase);

    /// <summary>When the model for the vectors cannot be reached, names are compared instead. The list gets worse, and nothing breaks.</summary>
    public async Task<IReadOnlyList<CatalogueEntry>> ShortlistAsync(string text, int count, CancellationToken cancel = default)
    {
        count = Math.Min(count, LongestShortlist);
        if (await NearestAsync([PromptText.Clean(text, LongestQuery)], count, cancel) is [{ Count: > 0 } nearest])
            return nearest.Select(hit => hit.Entry).ToList();
        return _byId.Values.Where(entry => text.Contains(entry.Name, StringComparison.OrdinalIgnoreCase)).Take(count).ToList();
    }

    /// <summary>The list as text for the prompt. What does not fit is left out as a whole entry, so Shown is what the model really gets.</summary>
    public static (string Prompt, IReadOnlyList<CatalogueEntry> Shown) ToPrompt(IEnumerable<CatalogueEntry> shortlist, int maxLength)
    {
        var lines = new StringBuilder();
        var shown = new List<CatalogueEntry>();
        foreach (var entry in shortlist)
        {
            var line = $"{entry.Id} | {PromptText.Clean(entry.Name, 200).ReplaceLineEndings(" ")}\n";
            if (lines.Length + line.Length > maxLength) break;
            lines.Append(line);
            shown.Add(entry);
        }
        return (PromptText.Fence("list", lines.ToString().TrimEnd('\n'), maxLength), shown);
    }

    /// <summary>
    /// The real entry for each suggestion, in the same order, or null. Without vectors only ids and equal names count: the answer
    /// of the model is paid for, and is not thrown away because another service has a bad day.
    /// </summary>
    /// <param name="suggestions">What the model gave.</param>
    /// <param name="shown">The entries that the model got. An id that was not among them is invented, even when it exists.</param>
    /// <param name="threshold">Too low, and wrong entries come in. Too high, and right ones are lost. Measure it with your own data.</param>
    /// <param name="cancel">Stops the call.</param>
    public async Task<IReadOnlyList<CatalogueEntry?>> ResolveAsync(
        IReadOnlyList<Suggestion> suggestions, IEnumerable<CatalogueEntry> shown, double threshold = 0.6, CancellationToken cancel = default)
    {
        var known = shown.ToLookup(entry => Plain(entry.Id));
        // Two entries with the same name: nobody can say which one was meant, so it is none.
        var result = suggestions
            .Select(suggestion => known[Plain(suggestion.Id)].FirstOrDefault() ?? (_byName[Name(suggestion)].ToList() is [var only] ? only : null))
            .ToArray();
        var open = Enumerable.Range(0, result.Length).Where(i => result[i] is null && Name(suggestions[i]) is { Length: > 0 } name && !_byName.Contains(name)).ToList();
        if (open.Count == 0) return result;
        var nearest = await NearestAsync(open.Select(i => PromptText.Clean(suggestions[i].Name, 200)).ToList(), 1, cancel);
        foreach (var (i, hits) in open.Zip(nearest))
            if (hits is [var (entry, similarity)] && similarity >= threshold) result[i] = entry;
        return result;
    }

    /// <summary>As the model has seen it, and as it gives it back.</summary>
    private static string Plain(string? id) => PromptText.Clean(PromptText.Unescape(id), 200).Trim();

    private static string Name(Suggestion suggestion) => suggestion.Name?.Trim() ?? "";

    /// <summary>One call for all texts. An empty list when there are no vectors.</summary>
    private async Task<IReadOnlyList<IReadOnlyList<(CatalogueEntry Entry, float Similarity)>>> NearestAsync(
        IReadOnlyList<string> texts, int count, CancellationToken cancel)
    {
        try
        {
            var found = await embeddings.GenerateAsync(texts, cancellationToken: cancel);
            return found.Select(IReadOnlyList<(CatalogueEntry, float)> (embedding) => vectors.Nearest(embedding.Vector.Span, count)
                .Where(hit => _byId.ContainsKey(hit.Key)).Select(hit => (_byId[hit.Key], hit.Similarity)).ToList()).ToList();
        }
        catch (Exception error) when (!cancel.IsCancellationRequested)
        {
            onProblem?.Invoke(error);
            return [];
        }
    }
}
