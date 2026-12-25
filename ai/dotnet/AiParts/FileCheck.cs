using System.IO.Compression;

namespace AiParts;

public sealed record FileLimits(long Bytes = 16 * 1024 * 1024, long UnpackedBytes = 300 * 1024 * 1024, int Parts = 10_000);

/// <summary>
/// Looks into a file before it is stored. The name says nothing: the first bytes say what it is. This is no virus scanner. If people from
/// outside can upload, you need one as well.
/// </summary>
public static class FileCheck
{
    private static readonly byte[] Pdf = "%PDF-"u8.ToArray(); // some programs write a few bytes before it
    private static readonly byte[] Zip = [0x50, 0x4B, 0x03, 0x04];
    private static readonly byte[] OldOffice = [0xD0, 0xCF, 0x11, 0xE0]; // also around an Office file with a password

    /// <summary>The same list as in ai/search/indexer.json. A kind that is only here would be uploaded and never found.</summary>
    public static IReadOnlyCollection<string> Extensions { get; } = [".pdf", ".docx", ".pptx", ".xlsx", ".txt", ".md", ".html", ".csv"];

    /// <summary>A sentence for the person who uploads, or null when the file is fine.</summary>
    /// <param name="fileName">Only its ending is used.</param>
    /// <param name="content">A stream that can go back to the start, such as a MemoryStream or a temporary file. It is at the start again afterwards.</param>
    /// <param name="limits">See <see cref="FileLimits"/>. Your search service has limits too, look them up.</param>
    public static string? Problem(string fileName, Stream content, FileLimits? limits = null)
    {
        limits ??= new FileLimits();
        content.Position = 0;
        var extension = Path.GetExtension(fileName).ToLowerInvariant();
        if (!Extensions.Contains(extension)) return $"Files with the ending '{extension}' are not possible. Possible are {string.Join(", ", Extensions)}.";
        if (content.Length == 0) return "The file is empty.";
        if (content.Length > limits.Bytes) return $"The file is larger than {limits.Bytes / 1024 / 1024} MB.";
        try
        {
            content.Position = 0;
            var start = new byte[1024];
            Array.Resize(ref start, content.ReadAtLeast(start, start.Length, throwOnEndOfStream: false));
            content.Position = 0;
            return extension switch
            {
                ".pdf" when start.AsSpan().IndexOf(Pdf) < 0 => "This is not a PDF file.",
                ".pdf" => Contains(content, "/Encrypt"u8) ? "This PDF file is protected. Save it without protection." : null,
                ".docx" or ".pptx" or ".xlsx" when start.AsSpan().StartsWith(OldOffice) => "This file has a password, or is from a very old version of Office.",
                ".docx" => start.AsSpan().StartsWith(Zip) ? Office(content, "word/", limits) : "This is not a Word file.",
                ".pptx" => start.AsSpan().StartsWith(Zip) ? Office(content, "ppt/", limits) : "This is not a PowerPoint file.",
                ".xlsx" => start.AsSpan().StartsWith(Zip) ? Office(content, "xl/", limits) : "This is not an Excel file.",
                _ => start is [0xFF, 0xFE, ..] or [0xFE, 0xFF, ..] || !Contains(content, "\0"u8) ? null : "This is not a text file.",
            };
        }
        catch (InvalidDataException)
        {
            return "The file is damaged.";
        }
        finally
        {
            content.Position = 0;
        }
    }

    private static string? Office(Stream content, string folder, FileLimits limits)
    {
        using var archive = new ZipArchive(content, ZipArchiveMode.Read, leaveOpen: true);
        if (archive.Entries.Count > limits.Parts) return "The file has too many parts.";
        if (archive.GetEntry("[Content_Types].xml") is null || !archive.Entries.Any(entry => entry.FullName.StartsWith(folder, StringComparison.OrdinalIgnoreCase)))
            return "The ending of the file does not fit to its content.";
        if (archive.Entries.Any(entry => entry.Name.Equals("vbaProject.bin", StringComparison.OrdinalIgnoreCase)))
            return "The file has macros. Save it without them.";
        // The size in the archive is only what the archive says about itself, so count while unpacking.
        var buffer = new byte[81_920];
        long unpacked = 0;
        foreach (var entry in archive.Entries)
        {
            using var part = entry.Open();
            for (int read; (read = part.Read(buffer)) > 0;)
                if ((unpacked += read) > limits.UnpackedBytes) return "The file becomes too large when it is unpacked.";
        }
        return null;
    }

    private static bool Contains(Stream content, ReadOnlySpan<byte> wanted)
    {
        var buffer = new byte[81_920];
        var kept = 0; // the end of the last block, because the word can be on the border of two
        for (int read; (read = content.Read(buffer, kept, buffer.Length - kept)) > 0;)
        {
            var filled = buffer.AsSpan(0, kept + read);
            if (filled.IndexOf(wanted) >= 0) return true;
            kept = Math.Min(wanted.Length - 1, filled.Length);
            filled[^kept..].CopyTo(buffer);
        }
        return false;
    }
}
