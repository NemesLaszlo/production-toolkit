using System.Numerics;
using System.Runtime.InteropServices;

namespace AiParts;

/// <summary>
/// Finds similar vectors in the memory of the process. For some ten thousand entries this is faster than a call to another
/// service, and it is one thing less to run. It never changes: build a new one, and replace the old one.
/// </summary>
public sealed class VectorIndex<TKey>
{
    private readonly TKey[] _keys;
    private readonly float[] _vectors; // one after the other, each with the length 1
    private readonly int _dimensions;

    public VectorIndex(IEnumerable<KeyValuePair<TKey, ReadOnlyMemory<float>>> entries)
    {
        var all = entries.ToList();
        _dimensions = all.Count == 0 ? 0 : all[0].Value.Length;
        _keys = all.Select(entry => entry.Key).ToArray();
        _vectors = new float[checked(all.Count * _dimensions)];
        for (var i = 0; i < all.Count; i++) Normalize(all[i].Value.Span, _vectors.AsSpan(i * _dimensions, _dimensions));
    }

    public int Count => _keys.Length;

    /// <summary>The nearest entries, best first. The similarity is 1 for the same direction, and 0 for nothing in common.</summary>
    public IReadOnlyList<(TKey Key, float Similarity)> Nearest(ReadOnlySpan<float> vector, int count)
    {
        if (Count == 0 || count <= 0) return [];
        var wanted = new float[_dimensions];
        Normalize(vector, wanted);
        var best = new PriorityQueue<int, float>();
        for (var i = 0; i < _keys.Length; i++)
        {
            best.Enqueue(i, Dot(_vectors.AsSpan(i * _dimensions, _dimensions), wanted));
            if (best.Count > count) best.Dequeue();
        }
        var result = new (TKey, float)[best.Count];
        for (var i = result.Length - 1; i >= 0; i--)
        {
            best.TryDequeue(out var index, out var similarity);
            result[i] = (_keys[index], similarity);
        }
        return result;
    }

    private void Normalize(ReadOnlySpan<float> from, Span<float> to)
    {
        if (from.Length != _dimensions)
            throw new ArgumentException($"This vector has {from.Length} dimensions, and the index has {_dimensions}. Was it made by another model?");
        var length = MathF.Sqrt(Dot(from, from));
        for (var i = 0; i < to.Length; i++) to[i] = length == 0 ? 0 : from[i] / length;
    }

    private static float Dot(ReadOnlySpan<float> a, ReadOnlySpan<float> b)
    {
        var wideA = MemoryMarshal.Cast<float, Vector<float>>(a);
        var wideB = MemoryMarshal.Cast<float, Vector<float>>(b);
        var sum = Vector<float>.Zero;
        for (var i = 0; i < wideA.Length; i++) sum += wideA[i] * wideB[i];
        var result = Vector.Sum(sum);
        for (var i = wideA.Length * Vector<float>.Count; i < a.Length; i++) result += a[i] * b[i];
        return result;
    }
}
