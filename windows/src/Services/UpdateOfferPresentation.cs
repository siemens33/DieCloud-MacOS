using System;
using System.Globalization;
using System.Text;

namespace DieCloud.Services;

internal static class UpdateOfferPresentation
{
    internal const int NotesLimit = 8000;
    internal const string NoNotes = "Описание изменений не предоставлено.";

    // Plain text only; reject control/bidi formatting, normalize newlines,
    // and cap layout work even when GitHub supplies an unusually long body.
    internal static string Notes(string? source)
    {
        if (string.IsNullOrWhiteSpace(source)) return NoNotes;
        var output = new StringBuilder(Math.Min(source.Length, NotesLimit));
        bool truncated = false, previousCR = false;
        int scanned = 0;
        foreach (Rune original in source.EnumerateRunes())
        {
            if (++scanned > NotesLimit * 4) { truncated = true; break; }
            Rune rune = original;
            int value = rune.Value;
            var category = Rune.GetUnicodeCategory(rune);
            if (value == '\n' && previousCR) { previousCR = false; continue; }
            previousCR = value == '\r';
            if (value is '\r' or '\n') rune = new Rune('\n');
            else if (value == '\t') rune = new Rune(' ');
            else if (category is UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.Surrogate) continue;
            if (output.Length + rune.Utf16SequenceLength > NotesLimit) { truncated = true; break; }
            output.Append(rune.ToString());
        }
        string notes = output.ToString().Trim();
        if (notes.Length == 0) return NoNotes;
        return truncated ? notes + "\n\n… Заметки сокращены." : notes;
    }

    internal static string FormatBytes(long bytes) =>
        (bytes / (1024d * 1024d)).ToString("0.#", CultureInfo.GetCultureInfo("ru-RU")) + " МБ";
}
