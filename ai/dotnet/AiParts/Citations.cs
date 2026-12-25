using System.Text;
using System.Text.RegularExpressions;

namespace AiParts;

/// <summary>What the model says: this document supports my answer, and these are its words.</summary>
public sealed record Citation(string Marker, string Quote, string Reason);

/// <summary>Verified: the words are really in the text that the model got. Otherwise show it as "in other words".</summary>
public sealed record CheckedCitation(ContextDocument Document, string Quote, string Reason, bool Verified);

/// <summary>Does not believe the model where the program can look for itself.</summary>
public static partial class Citations
{
    /// <summary>A few letters are in every document and prove nothing.</summary>
    private const int ShortestProof = 12;

    /// <summary>An invented marker is dropped. The document comes from what was found, never from the answer.</summary>
    public static IReadOnlyList<CheckedCitation> Check(IReadOnlyList<ContextDocument> documents, IEnumerable<Citation> citations)
    {
        var byMarker = documents.ToDictionary(document => document.Marker, StringComparer.OrdinalIgnoreCase);
        return citations
            .Where(citation => byMarker.ContainsKey(Bare(citation.Marker)))
            .Select(citation =>
            {
                var document = byMarker[Bare(citation.Marker)];
                var quote = PromptText.Clean(PromptText.Unescape(citation.Quote), 500);
                var words = Comparable(quote);
                var verified = words.Length >= ShortestProof &&
                    document.Texts.Any(text => Comparable(text).Contains(words, StringComparison.Ordinal));
                return new CheckedCitation(document, quote, PromptText.Clean(PromptText.Unescape(citation.Reason), 500), verified);
            })
            .ToList();
    }

    /// <summary>Removes markers such as [D9] from the text when there was no such document.</summary>
    public static string RemoveUnknownMarkers(string text, IReadOnlyList<ContextDocument> documents)
    {
        var known = documents.Select(document => document.Marker).ToHashSet(StringComparer.OrdinalIgnoreCase);
        for (var before = ""; before != text;) // again, because [D[D9]9] becomes [D9]
        {
            before = text;
            text = MarkerInText().Replace(text, match => known.Contains(match.Groups[1].Value) ? match.Value : "");
        }
        return text;
    }

    private static string Bare(string? marker) => (marker ?? "").Trim().Trim('[', ']');

    /// <summary>Spaces, quotation marks, dashes and capital letters often change on the way through a model.</summary>
    private static string Comparable(string text)
    {
        var result = new StringBuilder(text.Length);
        foreach (var c in text.Normalize(NormalizationForm.FormKC).ToLowerInvariant())
        {
            if (char.IsWhiteSpace(c) || "\"'\u201C\u201D\u201E\u2018\u2019\u00AB\u00BB".Contains(c)) continue;
            result.Append(c is >= '\u2010' and <= '\u2015' or '\u2212' ? '-' : c);
        }
        return result.ToString();
    }

    [GeneratedRegex(@" ?\[(D\d+)\]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex MarkerInText();
}
