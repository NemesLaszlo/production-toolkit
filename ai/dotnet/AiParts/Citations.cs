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
                var verified = document.Texts.Any(text => HasWords(text, quote));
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
            text = MarkerInText().Replace(text, match => known.Contains(PromptText.Clean(match.Groups[1].Value, 20)) ? match.Value : "");
        }
        return text;
    }

    private static string Bare(string? marker) => (marker ?? "").Trim().Trim('[', ']');

    /// <summary>Whole words only: "able to deliver" is no quote from "unable to deliver".</summary>
    private static bool HasWords(string text, string quote)
    {
        var (words, _) = Comparable(quote);
        var (all, starts) = Comparable(text);
        if (words.Length < ShortestProof) return false;
        for (var at = all.IndexOf(words, StringComparison.Ordinal); at >= 0; at = all.IndexOf(words, at + 1, StringComparison.Ordinal))
            if (starts[at] && (at + words.Length == all.Length || starts[at + words.Length])) return true;
        return false;
    }

    /// <summary>
    /// Spaces, quotation marks, dashes and capital letters often change on the way through a model. Starts says for each character
    /// that is left if a word can begin there. In languages without spaces, that is everywhere. "1,500", "1 500" and "non-refundable" are
    /// one word: "500 euros" is no quote from "1,500 euros".
    /// </summary>
    private static (string Text, List<bool> Starts) Comparable(string text)
    {
        var result = new StringBuilder(text.Length);
        var starts = new List<bool>(text.Length);
        var all = text.Normalize(NormalizationForm.FormKC).ToLowerInvariant();
        for (var i = 0; i < all.Length; i++)
        {
            var c = all[i];
            var inside = i > 0 && (IsLetter(all[i]) || Joins(all, i)) && (IsLetter(all[i - 1]) || Joins(all, i - 1));
            if (!char.IsWhiteSpace(c) && !"\"'\u201C\u201D\u201E\u2018\u2019\u00AB\u00BB".Contains(c))
            {
                result.Append(c is >= '\u2010' and <= '\u2015' or '\u2212' ? '-' : c);
                starts.Add(!inside);
            }
        }
        return (result.ToString(), starts);
    }

    private static bool IsLetter(char c) => char.IsLetterOrDigit(c) && c is < '\u0E00' or (>= '\u1E00' and < '\u2000');

    private static bool Joins(string text, int i) => i > 0 && i + 1 < text.Length && (text[i] is '-' or '\u2010' or '\u2011' or '.' or ',' or '\'' or '\u2019'
        ? IsLetter(text[i - 1]) && IsLetter(text[i + 1])
        : text[i] == ' ' && char.IsDigit(text[i - 1]) && char.IsDigit(text[i + 1]));

    [GeneratedRegex(@" ?\[(\p{Cf}*D[\d\p{Cf}\p{Mn}]*\d[\p{Cf}\p{Mn}]*)\]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex MarkerInText();
}
