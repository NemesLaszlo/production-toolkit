using Microsoft.Extensions.AI;

namespace AiParts;

/// <summary>An entry of a list that is too long for a prompt: products, skills, categories, cost centres.</summary>
public sealed record CatalogueEntry(string Id, string Name);

/// <summary>
/// The model gets a short list of candidates, and its answer is brought back to a real entry. It can suggest a name. Which
/// entry that is, or that there is none, is decided here.
/// </summary>
public sealed class Catalogue(
    IReadOnlyCollection<CatalogueEntry> entries, VectorIndex<string> vectors, IEmbeddingGenerator<string, Embedding<float>> embeddings)
{
    /// <summary>No setting can put more into a prompt than this.</summary>
    public const int LongestShortlist = 300;

    private readonly Dictionary<string, CatalogueEntry> _byId = entries.ToDictionary(entry => entry.Id);
    private readonly ILookup<string, CatalogueEntry> _byName = entries.ToLookup(entry => entry.Name, StringComparer.OrdinalIgnoreCase);

    /// <summary>When the model for the vectors cannot be reached, names are compared instead. The list gets worse, and nothing breaks.</summary>
    public async Task<IReadOnlyList<CatalogueEntry>> ShortlistAsync(string text, int count, CancellationToken cancel = default)
    {
        count = Math.Min(count, LongestShortlist);
        try
        {
            var vector = await embeddings.GenerateVectorAsync(text, cancellationToken: cancel);
            var nearest = vectors.Nearest(vector.Span, count).Where(hit => _byId.ContainsKey(hit.Key)).Select(hit => _byId[hit.Key]).ToList();
            if (nearest.Count > 0) return nearest;
        }
        catch (Exception) when (!cancel.IsCancellationRequested)
        {
            // The names are compared below.
        }
        return _byId.Values.Where(entry => text.Contains(entry.Name, StringComparison.OrdinalIgnoreCase)).Take(count).ToList();
    }

    /// <param name="id">What the model gave as id, when it chose from the list.</param>
    /// <param name="name">What the model gave as name.</param>
    /// <param name="shown">The short list that the model got. An id that was not on it is invented, even when it exists.</param>
    /// <param name="threshold">Too low, and wrong entries come in. Too high, and right ones are lost. Measure it with your own data.</param>
    /// <param name="cancel">Stops the call.</param>
    public async Task<CatalogueEntry?> ResolveAsync(
        string? id, string? name, IEnumerable<CatalogueEntry> shown, double threshold = 0.6, CancellationToken cancel = default)
    {
        if (id is not null && shown.Any(entry => entry.Id == id)) return _byId.GetValueOrDefault(id);
        if (string.IsNullOrWhiteSpace(name)) return null;
        if (_byName[name.Trim()].FirstOrDefault() is { } same) return same;
        var vector = await embeddings.GenerateVectorAsync(name, cancellationToken: cancel);
        return vectors.Nearest(vector.Span, 1) is [var (key, similarity)] && similarity >= threshold ? _byId.GetValueOrDefault(key) : null;
    }
}
