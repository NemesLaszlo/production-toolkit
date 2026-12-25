using System.Text;

namespace AiParts;

/// <summary>A piece of a document that the search has found.</summary>
public sealed record Chunk(string DocumentId, string Title, string Text);

/// <summary>A document as the model sees it. It gets a marker such as D1, and never learns the real id.</summary>
public sealed record ContextDocument(string Marker, string DocumentId, string Title, IReadOnlyList<string> Texts);

/// <summary>Shortest: a page with nothing but a title is near every question, and answers none.</summary>
public sealed record ContextLimits(int Chunks = 12, int ChunksPerDocument = 3, int Documents = 8, int Characters = 24_000, int Shortest = 100);

/// <summary>Chooses what goes into the prompt. The limits are here and not in the search, so no setting there exceeds them.</summary>
public static class PromptContext
{
    /// <summary>
    /// Takes the best chunk of each document, then the second best of each, and so on. So one long document cannot push out
    /// the others. Check the rights of the user before this, with your database and not with the search index. Ask the search for
    /// more than you need, about 30 for 12, because some are dropped on the way.
    /// </summary>
    public static IReadOnlyList<ContextDocument> Pick(IEnumerable<Chunk> bestFirst, ContextLimits? limits = null)
    {
        limits ??= new ContextLimits();
        var documents = bestFirst
            .Select(chunk => chunk with { Text = PromptText.Clean(chunk.Text, limits.Characters).Trim() })
            .Where(chunk => chunk.Text.Length >= Math.Max(1, limits.Shortest))
            .Distinct()
            .GroupBy(chunk => chunk.DocumentId)
            .Take(limits.Documents)
            .Select(group => (Found: group.Take(limits.ChunksPerDocument).ToList(), Picked: new List<string>()))
            .ToList();

        int chunks = 0, characters = 0;
        for (var round = 0; round < limits.ChunksPerDocument; round++)
        {
            foreach (var (found, picked) in documents.Where(document => document.Found.Count > round))
            {
                var length = PromptText.Escape(found[round].Text).Length;
                if (chunks >= limits.Chunks || characters + length > limits.Characters) continue;
                picked.Add(found[round].Text);
                chunks++;
                characters += length;
            }
        }

        return documents
            .Where(document => document.Picked.Count > 0)
            .Select((document, i) => new ContextDocument($"D{i + 1}", document.Found[0].DocumentId, document.Found[0].Title, document.Picked))
            .ToList();
    }

    public static string ToPrompt(IEnumerable<ContextDocument> documents)
    {
        var prompt = new StringBuilder("<documents>\n");
        foreach (var document in documents)
        {
            prompt.Append("<document id=\"").Append(Attribute(document.Marker, 20)).Append("\" title=\"").Append(Attribute(document.Title, 200)).Append("\">\n");
            prompt.AppendJoin("\n...\n", document.Texts.Select(PromptText.Escape));
            prompt.Append("\n</document>\n");
        }
        return prompt.Append("</documents>").ToString();
    }

    private static string Attribute(string text, int maxLength) =>
        PromptText.Escape(PromptText.Clean(text, maxLength)).Replace("\"", "&quot;").ReplaceLineEndings(" ");
}
