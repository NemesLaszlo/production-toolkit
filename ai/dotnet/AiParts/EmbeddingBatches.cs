using System.ClientModel;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.AI;

namespace AiParts;

/// <summary>Vectors for thousands of texts. Save them with <see cref="Hash"/>, and next time only the texts that changed are done.</summary>
public static class EmbeddingBatches
{
    /// <summary>Save it next to the vector. It changes with the text, the model and the number of dimensions, so vectors of two models never mix.
    /// If you change how long a text may be, make all vectors again.</summary>
    public static string Hash(string model, int dimensions, string text) =>
        Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"{model}\n{dimensions}\n{text}")));

    /// <summary>
    /// Gives each vector as soon as its group is ready, so that you can save it at once and continue after a stop. A group that is refused is
    /// cut in half until the one bad text is alone. When the service is full, the client waits and tries again, and then the error comes to
    /// you: two halves would only be more calls for a service without room.
    /// </summary>
    /// <param name="embeddings">The model.</param>
    /// <param name="texts">A key of your own for each text, such as the id of the entry.</param>
    /// <param name="onRefused">Gets the key of a text that the service does not take.</param>
    /// <param name="group">How many texts in one call.</param>
    /// <param name="longest">What is longer is cut. The part that matters most has to be the first one.</param>
    /// <param name="cancel">Stops it.</param>
    public static async IAsyncEnumerable<KeyValuePair<TKey, ReadOnlyMemory<float>>> CreateAsync<TKey>(
        IEmbeddingGenerator<string, Embedding<float>> embeddings, IEnumerable<KeyValuePair<TKey, string>> texts,
        Action<TKey, Exception>? onRefused = null, int group = 100, int longest = 8_000, [EnumeratorCancellation] CancellationToken cancel = default)
    {
        using var groups = texts
            .Select(text => KeyValuePair.Create(text.Key, PromptText.Clean(text.Value, longest)))
            .Where(text => !string.IsNullOrWhiteSpace(text.Value))
            .Chunk(group).GetEnumerator();
        var open = new Stack<KeyValuePair<TKey, string>[]>(); // the halves of a group that was refused
        var (works, refusals) = (false, 0);
        while (open.Count > 0 || groups.MoveNext())
        {
            if (!open.TryPop(out var some)) some = groups.Current;
            GeneratedEmbeddings<Embedding<float>> vectors;
            try
            {
                vectors = await embeddings.GenerateAsync(some.Select(text => text.Value), cancellationToken: cancel);
            }
            catch (ClientResultException refused) when (refused.Status is 400 or 413)
            {
                if (some.Length == 1)
                {
                    if (!works && ++refusals == 3) throw; // not the texts are wrong, but the model or the number of dimensions
                    onRefused?.Invoke(some[0].Key, refused);
                    continue;
                }
                open.Push(some[(some.Length / 2)..]);
                open.Push(some[..(some.Length / 2)]);
                continue;
            }
            works = true;
            for (var i = 0; i < some.Length; i++) yield return KeyValuePair.Create(some[i].Key, vectors[i].Vector);
        }
    }
}
