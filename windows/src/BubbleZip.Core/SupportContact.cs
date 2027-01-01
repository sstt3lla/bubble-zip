using System.Text.Json;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>Where Help → Contact support leads (`contact.json`, one file for Mac and Windows): a Telegram bot and a
/// mailbox. An empty value hides its button. Only the versions of the app and the system go into the links,
/// nothing about the connections.</summary>
public sealed partial record SupportContact(string TelegramBot, string Email)
{
    static readonly JsonSerializerOptions Options = new() { PropertyNameCaseInsensitive = true };
    public static SupportContact Parse(string json) => JsonSerializer.Deserialize<SupportContact>(json, Options)!;

    [GeneratedRegex(@"\A[A-Za-z][A-Za-z0-9_]{4,31}\z")] private static partial Regex Bot();
    [GeneratedRegex(@"\A[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z")] private static partial Regex Mailbox();
    [GeneratedRegex(@"\A[A-Za-z0-9_-]{1,64}\z")] private static partial Regex Start();

    public bool HasTelegram => Bot().IsMatch(TelegramBot);
    public bool HasEmail => Mailbox().IsMatch(Email);
    public bool IsEmpty => !HasTelegram && !HasEmail;

    /// <summary>Telegram allows only letters, digits, "_" and "-" in the start value: `win_2-8-0_10-0-19045`.</summary>
    public string? TelegramUrl(string app, string system)
    {
        if (!HasTelegram) return null;
        var start = string.Join('_', OperatingSystem.IsLinux() ? "linux" : "win", app, system).Replace('.', '-');
        return $"https://t.me/{TelegramBot}" + (Start().IsMatch(start) ? $"?start={start}" : "");
    }

    public string? MailUrl(string subject, string body) => HasEmail
        ? $"mailto:{Email}?subject={Uri.EscapeDataString(subject)}&body={Uri.EscapeDataString(body.Replace("\n", "\r\n", StringComparison.Ordinal))}" : null;
}
