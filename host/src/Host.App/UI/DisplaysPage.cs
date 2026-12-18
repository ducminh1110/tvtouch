using Avalonia.Controls;
using Avalonia.Threading;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Platform;
using TVTouch.Host.App.Runtime;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.App.UI;

/// <summary>Màn hình và tuỳ chọn: chọn tivi, cỡ inch, độ phân giải, chế độ nhập, tuỳ chọn hiển thị (spec 6.7.3).</summary>
internal sealed class DisplaysPage : UserControl
{
    private readonly HostRuntime _rt;
    private readonly ComboBox _displays = new() { MinWidth = 420 };
    private readonly NumericUpDown _inch = new() { Minimum = 0, Maximum = 150, Increment = 1, FormatString = "0.#", Width = 160 };
    private readonly TextBlock _info = Ui.Text("", 12);
    private List<DisplayInfo> _items = [];
    private bool _loading;

    public DisplaysPage(HostRuntime rt)
    {
        _rt = rt;
        var s = rt.Settings.Current;
        _inch.Value = (decimal?)s.DiagonalInch ?? 0;

        var mode = new ComboBox { ItemsSource = new[] { L.ModeTouch, L.ModeMouse }, SelectedIndex = s.InputMode == InputMode.Mouse ? 1 : 0, Width = 200 };
        if (OperatingSystem.IsMacOS()) { mode.SelectedIndex = 1; mode.IsEnabled = false; } // macOS: chỉ chế độ chuột
        mode.SelectionChanged += (_, _) => { if (!_loading) rt.SetInputMode(mode.SelectedIndex == 1 ? InputMode.Mouse : InputMode.Touch); };

        var rings = Check(L.ShowRings, s.ShowTouchRings, v => { rt.Overlay.ShowTouchRings = v; rt.Settings.Update(x => x.ShowTouchRings = v); });
        var kb = Check(L.ShowKeyboard, s.ShowKeyboardButton, v => { rt.Overlay.ShowKeyboardButton = v; rt.Settings.Update(x => x.ShowKeyboardButton = v); });
        var hover = Check(L.HoverCursor, rt.State.Touch.HoverMovesCursor, v => rt.UpdateTouchConfig(c => c.HoverMovesCursor = v));
        var autostart = Check(L.StartWithOs, s.StartWithOs, v => { Autostart.Set(v); rt.Settings.Update(x => x.StartWithOs = v); });
        var annotate = Check(L.Annotate, false, rt.SetAnnotation);
        var lang = new ComboBox { ItemsSource = new[] { "Tiếng Việt", "English" }, SelectedIndex = s.Language == "en" ? 1 : 0, Width = 200 };
        lang.SelectionChanged += (_, _) => rt.Settings.Update(x => x.Language = lang.SelectedIndex == 1 ? "en" : "vi");

        _displays.SelectionChanged += (_, _) =>
        {
            if (_loading || _displays.SelectedIndex < 0 || _displays.SelectedIndex >= _items.Count) return;
            rt.SelectDisplay(_items[_displays.SelectedIndex].Id, (double?)_inch.Value is > 0 ? (double)_inch.Value! : null, fromSensor: false);
        };
        _inch.ValueChanged += (_, _) =>
        {
            if (_loading || _inch.Value is not > 0) return;
            var id = rt.State.SelectedDisplayId ?? _items.FirstOrDefault()?.Id;
            if (id is not null) rt.SelectDisplay(id, (double)_inch.Value!.Value, fromSensor: false);
        };

        Content = Ui.Scroll(Ui.Column(
            Ui.Header(L.TabDisplays),
            Ui.Text(L.DisplaysPick), _displays,
            Ui.Text(L.DisplaysInch), _inch,
            _info,
            Ui.Row(Ui.Text(L.InputMode, wrap: false), mode),
            rings, kb, hover, annotate, autostart,
            Ui.Row(Ui.Text(L.Language, wrap: false), lang)));

        if (rt.Displays is not null) rt.Displays.DisplaysChanged += () => Dispatcher.UIThread.Post(Reload);
        rt.StatusChanged += () => Dispatcher.UIThread.Post(UpdateInfo);
        Reload();
    }

    private static CheckBox Check(string text, bool value, Action<bool> changed)
    {
        var c = new CheckBox { Content = text, IsChecked = value };
        c.IsCheckedChanged += (_, _) => changed(c.IsChecked == true);
        return c;
    }

    private void Reload()
    {
        _loading = true;
        try
        {
            _items = _rt.Displays?.GetDisplays().ToList() ?? [];
            _displays.ItemsSource = _items.Select(d => L.F("DisplaysInfo", d.Name, d.WidthPx, d.HeightPx, d.Scale, d.IsPrimary ? L.Primary : "")).ToList();
            var sel = DisplaySelector.Select(_items, _rt.State.SelectedDisplayId);
            _displays.SelectedIndex = sel is null ? -1 : _items.IndexOf(sel);
        }
        finally { _loading = false; }
        UpdateInfo();
    }

    private void UpdateInfo()
    {
        if (_rt.Mapper is { } m) _info.Text = L.F("DisplaysPhysical", m.WidthMm, m.HeightMm, m.PhysicalSizeSource);
    }
}
