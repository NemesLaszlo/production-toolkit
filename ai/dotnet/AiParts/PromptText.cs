using System.Globalization;
using System.Net;
using System.Text;

namespace AiParts;

/// <summary>
/// Text of users, files and mails on its way into a prompt. It is data and never an instruction, so it is cleaned, cut
/// and put between tags that it cannot close itself. This makes an attack harder and does not make it impossible: what
/// the model may do, and what happens with its answer, have to be limited as well.
/// </summary>
public static class PromptText
{
    /// <summary>Puts text between tags. Say in the system prompt what is in these tags, and that it is only data.</summary>
    public static string Fence(string tag, string? text, int maxLength) => $"<{Tag(tag)}>\n{Escape(Clean(text, maxLength))}\n</{tag}>";

    /// <summary>
    /// Removes characters that a person does not see and a model reads, such as zero-width characters and Unicode tags.
    /// The joiners go too: a joined emoji falls into its parts, and some scripts look a little different.
    /// </summary>
    public static string Clean(string? text, int maxLength)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var clean = new StringBuilder(Math.Min(text.Length, maxLength));
        foreach (var rune in text.EnumerateRunes())
        {
            if (IsHidden(rune)) continue;
            if (clean.Length + rune.Utf16SequenceLength > maxLength) break;
            clean.Append(rune.ToString());
        }
        return clean.ToString();
    }

    public static string Escape(string text) => text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;");

    /// <summary>A model sometimes repeats escaped text. This makes it comparable again. Never show the result as HTML.</summary>
    public static string Unescape(string? text) => WebUtility.HtmlDecode(text ?? "");

    private static bool IsHidden(Rune rune) => rune.Value is not ('\t' or '\n' or '\r') &&
        (Rune.GetUnicodeCategory(rune) is UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.PrivateUse
         // The other characters that Unicode calls "default ignorable": fillers, selectors, the grapheme joiner
         || rune.Value is 0x034F or 0x115F or 0x1160 or 0x17B4 or 0x17B5 or (>= 0x180B and <= 0x180F) or 0x2065 or 0x3164
             or (>= 0xFE00 and <= 0xFE0F) or 0xFFA0 or (>= 0xFFF0 and <= 0xFFF8) or (>= 0xE0000 and <= 0xE0FFF));

    private static string Tag(string tag) => tag.Length > 0 && tag.All(c => char.IsAsciiLetterLower(c) || c == '_')
        ? tag
        : throw new ArgumentException("A tag has small letters and _ only.", nameof(tag));
}
