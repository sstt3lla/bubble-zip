namespace BubbleZip.Core;

/// <summary>Words for the choices, as files and agents write them: `proxy`, `split`, `website`.</summary>
public static class Words
{
    public static string Word<T>(this T value) where T : struct, Enum => value.ToString().ToLowerInvariant();

    /// <summary>Names only: Enum.TryParse alone would also take "2".</summary>
    public static T? Parse<T>(string? word) where T : struct, Enum =>
        word is { Length: > 0 } && char.IsLetter(word[0]) && Enum.TryParse<T>(word, true, out var v) && Enum.IsDefined(v) ? v : null;

    /// <summary>Split was called Mixed up to 2.7.3: agents may still use that word.</summary>
    public static RoutingMode? ParseMode(string? name) => name == "mixed" ? RoutingMode.Split : Parse<RoutingMode>(name);
}
