using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Help → Contact support. The code opens the same chat on a phone: when the protection cut this PC off,
/// the link here would not open.</summary>
public static class ContactView
{
    static readonly Lazy<SupportContact> Saved = new(() => SupportContact.Parse(Icon.Resource("Support/contact.json")));

    /// <summary>The screenshots show the window before the real names are known.</summary>
    public static SupportContact Contact => Saved.Value.IsEmpty && Model.IsSandbox ? new("example_bot", "support@example.com") : Saved.Value;

    /// <summary>On Linux the version of Ubuntu: the kernel's own number says little.</summary>
    static string Windows => OperatingSystem.IsLinux() ? System.Runtime.InteropServices.RuntimeInformation.OSDescription : Environment.OSVersion.Version.ToString(3);

    public static Control Sheet(Action close)
    {
        var letter = Contact.MailUrl(L("Bubble Zip: my question"), L("What happened, or what is missing:") + "\n\n\n" + L("What I did before that:") + "\n\n\n"
            + L("Please do not write passwords, subscription links or proxy addresses here.") + "\n" + $"Bubble Zip {AppModel.AppVersion}, {(OperatingSystem.IsLinux() ? "Linux" : "Windows")} {Windows}");
        return SupportView.Cornered(V(20,
            V(4, Text(L("Contact support"), 17, FontWeight.Bold, center: true), Text(L("Tell us what is broken, share an idea or your impression."), 12, color: Th.Label2, wrap: true, center: true)).Pad(12, 0),
            Contact.TelegramUrl(AppModel.AppVersion, Environment.OSVersion.Version.ToString(3)) is { } chat ? SupportView.Light(() => Chat(chat)) : null,
            letter is null ? null : Mail(letter)), close);
    }

    static Control Chat(string url)
    {
        Control? code = null;
        if (QrEncoder.VersionFor(Bytes(url)) is { } version && QrEncoder.Grid(url, version) is { } grid)
        {
            var qr = new QrView { Width = 168, Height = 168 }.Named(L("QR code of the support chat"));
            qr.Set(grid);
            code = Z(qr, new Icon("filled/help-circle", 168 * SupportQr.LogoShare, Th.Accent) { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center })
                .Align(HorizontalAlignment.Center);
        }
        return new Border
        {
            Background = Th.Rgb(0xF4F4F4), CornerRadius = new(16), Padding = new(20),
            Child = V(16, code, Text(L("No internet on this PC? Scan the code with your phone."), 12, color: Th.Label2, wrap: true, center: true),
                Capsule(L("Open Telegram"), () => Model.Open(url), Kind.Prominent).Align(HorizontalAlignment.Center)),
        };
    }

    static int Bytes(string text) => System.Text.Encoding.UTF8.GetByteCount(text);

    static Control Mail(string url)
    {
        Tap copy = null!;
        copy = Capsule(L("Copy Address"), async () =>
        {
            Desktop.Copy(Contact.Email);
            var title = (TextBlock)copy.Content!;
            title.Text = L("Copied");
            await Task.Delay(2000);
            title.Text = L("Copy Address");
        });
        return V(8, H(8, Capsule(L("Write an Email"), () => Model.Open(url)), copy).Align(HorizontalAlignment.Center), Text(Contact.Email, 12, color: Th.Label2, center: true));
    }
}
