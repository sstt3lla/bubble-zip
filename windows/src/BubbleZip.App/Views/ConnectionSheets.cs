using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Paste anything: a SOCKS5/HTTP proxy, a VPN server link or a subscription is recognized. The “Detected” box under the
/// field is shared with Setup Assistant.</summary>
public sealed class ConnectionForm
{
    public string Link { get; private set; } = "";
    public ProxyScheme Scheme { get; private set; } = ProxyScheme.Socks5;
    public string Name { get; private set; } = "";
    public UpdateInterval Interval { get; private set; } = UpdateInterval.Hour1;
    public LoadedServers? Loaded { get; private set; }
    /// <summary>The link, the type or the list of servers changed.</summary>
    public event Action? Changed;

    readonly bool showInterval;
    readonly TextBox input;
    readonly ContentControl box = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch };
    TextBlock? servers;
    TextBox? nameInput;
    bool nameEdited, filling;
    CancellationTokenSource? loading;

    public Control Field { get; }
    public Control Preview => box;

    public ConnectionForm(string prompt, bool showInterval = true)
    {
        this.showInterval = showInterval;
        (Field, input) = SecretFieldsView.Link("", prompt, SetLink);
    }

    public void Fill(string link) => input.Text = link;
    public void Focus() => input.Focus();

    public DetectedLink Detected => LinkParser.Detect(Link, Scheme);

    public bool Ready => Detected switch
    {
        DetectedLink.Proxy => true,
        DetectedLink.Server v => v.Parsed.Outbound is not null,
        DetectedLink.Subscription => Loaded?.Servers.Any(s => s.IsSupported) == true,
        _ => false,
    };

    void SetLink(string link)
    {
        if (link == Link) return;
        Link = link;
        // A pasted socks5:// or http:// link sets the type; bare input keeps the picker.
        if (LinkParser.ExplicitProxyScheme(link) is { } s) Scheme = s;
        Loaded = null;
        var d = Detected;
        if (!nameEdited) Name = DefaultName(d);
        Rebuild(d);
        loading?.Cancel();
        if (d is DetectedLink.Server or DetectedLink.Subscription) _ = Load(loading = new());
        Changed?.Invoke();
    }

    async Task Load(CancellationTokenSource mine)
    {
        try
        {
            await Task.Delay(350, mine.Token); // while typing
            var r = await Model.LoadServers(Link.Trim());
            if (mine.IsCancellationRequested) return;
            Loaded = r;
            var ok = r.Servers.Count(s => s.IsSupported);
            Say(ok == r.Servers.Count ? LF($"{ok} found") : LF($"{r.Servers.Count} found · {ok} supported"), ok == 0 ? Th.Red : Th.Label2);
        }
        catch (OperationCanceledException) when (mine.IsCancellationRequested) { return; }
        catch (Exception e) when (AppModel.IsExpected(e)) { if (!mine.IsCancellationRequested) Say(e.Message, Th.Red); }
        Changed?.Invoke();
    }

    void Say(string text, IBrush color) { if (servers is not null) (servers.Text, servers.Foreground) = (text, color); }

    void Rebuild(DetectedLink d)
    {
        servers = null;
        if (d is DetectedLink.Invalid bad) { box.Content = Link.Length == 0 ? null : Callout(bad.Reason); return; }
        // The box stays while the same kind of link is typed on: only the texts change.
        var vpn = d is not DetectedLink.Proxy;
        var rows = new List<Control?>
        {
            // Providers give a bare address; the user says what kind it is.
            vpn ? FormRow(L("Detected"), icon: "filled/shield-lock", tint: Th.Purple, accessory: Text(d.KindTitle, color: Th.Label2))
                : FormRow(L("Proxy type"), icon: "filled/server", tint: Th.Blue, accessory: Choose(() => Scheme, Enum.GetValues<ProxyScheme>(), s => s.Title(), s => { Scheme = s; Rebuild(Detected); Changed?.Invoke(); }, L("Proxy type"))),
        };
        filling = true;
        nameInput = Input(Name, "", t => { if (filling || t == Name) return; Name = t; nameEdited = true; Changed?.Invoke(); }, trailing: true).With(t => { t.Width = 200; t.Foreground = Th.Label2; }).Named(L("Name"));
        filling = false;
        rows.Add(FormRow(L("Name"), accessory: nameInput));
        if (d is DetectedLink.Proxy { Draft: var p })
            rows.Add(FormRow(L("Address"), accessory: Text($"{new ProxyConnection { Host = p.Host }.MaskedHost}:{p.Port}", 12, color: Th.Label2).With(t => t.FontFamily = Th.Mono)));
        else
        {
            servers = Text(L("Checking…"), 12, color: Th.Label2, wrap: true).With(t => { t.MaxWidth = 240; t.MaxLines = 3; t.TextAlignment = TextAlignment.Right; });
            rows.Add(FormRow(L("Servers"), accessory: servers));
            if (d is DetectedLink.Subscription && showInterval)
                rows.Add(FormRow(L("Update every"), accessory: Choose(() => Interval, Enum.GetValues<UpdateInterval>(), i => i.Title(), i => Interval = i, L("Update every"))));
        }
        box.Content = Section(null, rows, iconInset: false);
    }

    /// <summary>A picker over values that are not in the model.</summary>
    public static Control Choose<T>(Func<T> value, IEnumerable<T> all, Func<T, string> title, Action<T> change, string name) where T : notnull =>
        Picker(value, () => [.. all.Select(v => (v, title(v)))], v => { change(v); Model.Notify(); }, name);

    static string DefaultName(DetectedLink d)
    {
        switch (d)
        {
            case DetectedLink.Proxy { Draft: var p }: return !string.IsNullOrEmpty(p.Name) ? p.Name : Model.Data.Proxies.Count == 0 ? L("Main Proxy") : LF($"Proxy {Model.Data.Proxies.Count + 1}");
            case DetectedLink.Server v: return v.Parsed.Name;
            case DetectedLink.Subscription s:
                var label = Uri.TryCreate(s.Url, UriKind.Absolute, out var u) ? u.Host.Split('.')[0] : "VPN";
                return (label.Length > 0 ? char.ToUpperInvariant(label[0]) + label[1..] : label) + L(" VPN");
            default: return "";
        }
    }

    /// <summary>Saves the connection. Returns the new subscription, or null for a proxy.</summary>
    public async Task<VpnSubscription?> Save(bool? makeActive = null)
    {
        switch (Detected)
        {
            case DetectedLink.Proxy p: Model.AddProxy(p.Draft, Name, makeActive); return null;
            case DetectedLink.Invalid bad: throw new CoreException(bad.Reason);
            default: return await Model.AddSubscription(Link.Trim(), Name, Interval, Loaded);
        }
    }
}

public static class AddConnection
{
    public static void Open(bool vpn, string? link = null) => Desktop.Sheet(close =>
    {
        var form = new ConnectionForm(vpn ? "https://…, vless://…, trojan://…, hy2://…" : "user:password@host:port");
        var error = Text("", 12, color: Th.Red, wrap: true).With(t => t.IsVisible = false);
        void Fail(string? text) => (error.Text, error.IsVisible) = (text, text is not null);
        Tap add = null!;
        add = Capsule(L("Add"), async () =>
        {
            add.IsEnabled = false;
            try { await form.Save(); close(); }
            catch (Exception e) when (AppModel.IsExpected(e)) { Fail(e.Message); add.IsEnabled = form.Ready; }
        }, Kind.Prominent).Default();
        add.IsEnabled = false;
        form.Changed += () => { add.IsEnabled = form.Ready; Fail(null); };
        if (link is not null) form.Fill(link);
        form.Field.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(form.Focus);
        return Shell.Sheet(L("Add Connection"), L("Paste a proxy address as your provider gave it, a VPN server link or a subscription link (a Happ link works too)."),
            V(12, form.Field, form.Preview, error),
            LinkButton(L("Scan QR Code…"), async () =>
            {
                if (await Desktop.PickFile(L("Choose a picture of the QR code"), "*.png", "*.jpg", "*.jpeg", "*.bmp", "*.webp", "*.gif") is not { } path) return;
                if (await Task.Run(() => QrPicture.Read(path)) is { } text) form.Fill(text); else Fail(L("No QR code was found in this picture."));
            }), Spacer(), Capsule(L("Cancel"), close), add);
    });
}

public static class QrPicture
{
    public static string? Read(string path)
    {
        try
        {
            using var file = File.OpenRead(path);
            using var picture = WriteableBitmap.Decode(file);
            using var frame = picture.Lock();
            var (w, h) = (frame.Size.Width, frame.Size.Height);
            var gray = new byte[w * h];
            unsafe
            {
                for (var y = 0; y < h; y++)
                {
                    var row = (byte*)frame.Address + (long)y * frame.RowBytes;
                    // Clear parts count as white paper.
                    for (var x = 0; x < w; x++) { var p = row + x * 4; gray[y * w + x] = (byte)Math.Min((p[0] + 2 * p[1] + p[2]) / 4 + 255 - p[3], 255); }
                }
            }
            var reader = new ZXing.BarcodeReaderGeneric { AutoRotate = true, Options = { PossibleFormats = [ZXing.BarcodeFormat.QR_CODE], TryHarder = true, TryInverted = true } };
            return reader.Decode(new ZXing.RGBLuminanceSource(gray, w, h, ZXing.RGBLuminanceSource.BitmapFormat.Gray8))?.Text;
        }
        // Whatever is wrong with the file, there is no code in it.
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException or NotSupportedException) { return null; }
    }
}

public static class EditConnection
{
    static TextBox Field(string text, string title, Action<string> change, bool mono = false) => Input(text, "", change, trailing: true, mono: mono).With(t => { t.Width = 220; t.Foreground = Th.Label2; }).Named(title);

    static Control Delete(Action close, Action ask) => LinkButton(L("Delete"), () => { close(); ask(); }, Th.Red);

    public static void Proxy(ProxyConnection old) => Desktop.Sheet(close =>
    {
        var p = DataStore.Copy(new AppData { Proxies = [old] }).Proxies[0];
        // Address and user are kept outside the document, so a copy of it has none.
        (p.Host, p.Username, p.HasPassword) = (old.Host, old.Username, old.HasPassword);
        var (password, port) = ("", p.Port.ToString(System.Globalization.CultureInfo.InvariantCulture));
        Tap save = null!;
        void Check() { if (save is not null) save.IsEnabled = p.Name.Trim().Length > 0 && p.Host.Trim().Length > 0 && int.TryParse(port, out var n) && n is >= 1 and <= 65535; }
        save = Capsule(L("Save"), () =>
        {
            p.Port = int.Parse(port, System.Globalization.CultureInfo.InvariantCulture);
            p.Host = p.Host.Trim();
            Model.UpdateProxy(p, password.Length == 0 ? null : password);
            close();
        }, Kind.Prominent).Default();
        var form = Section(null,
        [
            FormRow(L("Name"), accessory: Field(p.Name, L("Name"), t => { p.Name = t; Check(); })),
            FormRow(L("Type"), accessory: ConnectionForm.Choose(() => p.Scheme, Enum.GetValues<ProxyScheme>(), s => s.Title(), s => p.Scheme = s, L("Type"))),
            FormRow(L("Host"), accessory: SecretFieldsView.InRow(p.Host, L("Host"), p.MaskedHost, t => { p.Host = t; Check(); })),
            FormRow(L("Port"), accessory: Field(port, L("Port"), t => { port = t.Trim(); Check(); }, mono: true)),
            FormRow(L("User name"), accessory: SecretFieldsView.InRow(p.Username ?? "", L("User name"), L("None"), t => p.Username = t.Length == 0 ? null : t)),
            FormRow(L("Password"), accessory: SecretFieldsView.InRow("", L("Password"), p.HasPassword ? L("Unchanged") : L("None"), t => password = t, p.HasPassword ? () => Saved(p.SecretKey) : null)),
            FormRow(L("Country"), accessory: Field(p.Country ?? "", L("Country"), t => p.Country = t.Length == 0 ? null : t)),
        ], iconInset: false);
        Check();
        return Shell.Sheet(L("Edit Proxy"), null, V(12, form, Sub(L("Address, user and password are kept encrypted on this PC, never shown in screenshots or to AI agents."), wrap: true)),
            Delete(close, () => Model.ConfirmDeleteProxy(old)), Spacer(), Capsule(L("Cancel"), close), save);
    });

    static string? Saved(string key)
    {
        try { return Model.Secrets.Get(key); } catch (CoreException) { return null; }
    }

    public static void Subscription(VpnSubscription s) => Desktop.Sheet(close =>
    {
        var original = Saved(s.UrlSecretKey) ?? "";
        var (name, interval, link) = (s.Name, s.UpdateInterval, original);
        Tap save = null!;
        save = Capsule(L("Save"), () =>
        {
            Model.Edit(d => { if (d.Subscriptions.FirstOrDefault(x => x.Id == s.Id) is { } x) (x.Name, x.UpdateInterval) = (name.Trim(), interval); });
            var fresh = link.Trim();
            if (fresh.Length > 0 && fresh != original)
            {
                try { Model.Secrets.Set(s.UrlSecretKey, fresh); _ = Model.RefreshSubscription(s.Id); }
                catch (CoreException e) { Model.LastError = e.Message; }
            }
            close();
        }, Kind.Prominent).Default();
        return Shell.Sheet(s.Kind == SubscriptionKind.Single ? L("Edit VPN Server") : L("Edit Subscription"), null, V(12,
            SecretFieldsView.Link(original, "https://…, vless://…, trojan://…, hy2://…", t => link = t).View,
            Section(null,
            [
                FormRow(L("Name"), accessory: Field(name, L("Name"), t => { name = t; if (save is not null) save.IsEnabled = t.Trim().Length > 0; })),
                s.Kind == SubscriptionKind.Subscription ? FormRow(L("Update every"), accessory: ConnectionForm.Choose(() => interval, Enum.GetValues<UpdateInterval>(), i => i.Title(), i => interval = i, L("Update every"))) : null,
            ], iconInset: false),
            Sub(L("The link is kept encrypted on this PC. New servers are announced, never applied silently."), wrap: true)),
            Delete(close, () => Model.ConfirmDeleteSubscription(s)), Spacer(), Capsule(L("Cancel"), close), save);
    });
}
