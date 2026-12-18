using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace TVTouch.Host.App.UI;

/// <summary>Tiện ích dựng giao diện bằng mã.</summary>
internal static class Ui
{
    public static TextBlock Text(string text, double size = 14, FontWeight weight = FontWeight.Normal, bool wrap = true) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
    };

    public static TextBlock Header(string text) => Text(text, 20, FontWeight.SemiBold);

    public static Button Btn(string text, Action onClick)
    {
        var b = new Button { Content = text, MinWidth = 100 };
        b.Click += (_, _) => onClick();
        return b;
    }

    public static StackPanel Row(params Control[] children)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static StackPanel Column(params Control[] children)
    {
        var p = new StackPanel { Spacing = 12, Margin = new Thickness(20) };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static ScrollViewer Scroll(Control c) => new() { Content = c, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
}
