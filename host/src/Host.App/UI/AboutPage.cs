using System.Runtime.InteropServices;
using Avalonia.Controls;
using Avalonia.Media;
using TVTouch.Host.App.Localization;

namespace TVTouch.Host.App.UI;

/// <summary>Giới thiệu: phiên bản, giấy phép thư viện (spec 6.7.6).</summary>
internal sealed class AboutPage : UserControl
{
    public AboutPage()
    {
        var version = typeof(AboutPage).Assembly.GetName().Version?.ToString(3) ?? "1.0.0";
        string notices;
        using (var s = typeof(AboutPage).Assembly.GetManifestResourceStream("THIRD-PARTY-NOTICES.txt"))
            notices = s is null ? "" : new StreamReader(s).ReadToEnd();
        Content = Ui.Scroll(Ui.Column(
            Ui.Header("TVTouch Host"),
            Ui.Text(L.F("AboutText", version, Environment.Version, RuntimeInformation.OSDescription)),
            Ui.Header(L.Licenses),
            new TextBlock { Text = notices, FontFamily = new FontFamily("monospace"), FontSize = 12, TextWrapping = TextWrapping.Wrap }));
    }
}
