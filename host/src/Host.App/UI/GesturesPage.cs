using Avalonia.Controls;
using Avalonia.Layout;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;
using TVTouch.Host.Core.Gestures;

namespace TVTouch.Host.App.UI;

/// <summary>Bảng cử chỉ → hành động: thêm/sửa/xoá, lưu JSON (spec 6.6, 6.7.4).</summary>
internal sealed class GesturesPage : UserControl
{
    private readonly HostRuntime _rt;
    private readonly StackPanel _rows = new() { Spacing = 6 };
    private readonly ComboBox _gesture = new() { ItemsSource = Enum.GetNames<GestureKind>(), Width = 240 };
    private readonly ComboBox _type = new() { ItemsSource = Enum.GetNames<GestureActionType>(), Width = 200 };
    private readonly ComboBox _builtIn = new() { ItemsSource = Enum.GetNames<BuiltInAction>(), Width = 200 };
    private readonly TextBox _value = new() { Width = 360, Watermark = "Ctrl+Alt+T · C:\\app.exe · https://… · cmd" };
    private readonly TextBox _args = new() { Width = 360 };
    private GestureBinding? _editing;

    public GesturesPage(HostRuntime rt)
    {
        _rt = rt;
        _gesture.SelectedIndex = 0;
        _type.SelectedIndex = 0;
        _builtIn.SelectedIndex = 0;
        var editor = new StackPanel
        {
            Spacing = 8,
            Children =
            {
                Ui.Row(Ui.Text(L.GestureCol, wrap: false), _gesture),
                Ui.Row(Ui.Text(L.ActionType, wrap: false), _type, _builtIn),
                Ui.Text(L.ActionValue, 12), _value,
                Ui.Text(L.ActionArgs, 12), _args,
                Ui.Row(Ui.Btn(L.Save, Save), Ui.Btn(L.Add, () => { _editing = null; Save(); }), Ui.Btn(L.Defaults, () => { _rt.SaveGestures(GestureMap.Defaults()); Rebuild(); })),
            },
        };
        Content = Ui.Scroll(Ui.Column(Ui.Header(L.TabGestures), Ui.Text(L.GesturesHint, 12), _rows, new Separator(), editor));
        Rebuild();
    }

    private void Rebuild()
    {
        _rows.Children.Clear();
        foreach (var b in _rt.Gestures.Bindings.ToList())
        {
            var binding = b;
            _rows.Children.Add(Ui.Row(
                new TextBlock { Text = b.Gesture.ToString(), Width = 220, VerticalAlignment = VerticalAlignment.Center },
                new TextBlock { Text = b.Action.Describe(), Width = 320, VerticalAlignment = VerticalAlignment.Center },
                Ui.Btn(L.Edit, () => Load(binding)),
                Ui.Btn(L.Delete, () =>
                {
                    var map = _rt.Gestures;
                    map.Bindings.Remove(binding);
                    _rt.SaveGestures(map);
                    Rebuild();
                })));
        }
    }

    private void Load(GestureBinding b)
    {
        _editing = b;
        _gesture.SelectedItem = b.Gesture.ToString();
        _type.SelectedItem = b.Action.Type.ToString();
        if (b.Action.BuiltIn is { } bi) _builtIn.SelectedItem = bi.ToString();
        _value.Text = b.Action.Type switch
        {
            GestureActionType.Hotkey => b.Action.Keys,
            GestureActionType.LaunchApp => b.Action.Path,
            GestureActionType.OpenUrl => b.Action.Url,
            GestureActionType.RunCommand => b.Action.Command,
            _ => "",
        };
        _args.Text = b.Action.Args;
    }

    private void Save()
    {
        if (_gesture.SelectedItem is not string g || _type.SelectedItem is not string t) return;
        var type = Enum.Parse<GestureActionType>(t);
        var v = _value.Text?.Trim();
        var action = new GestureAction { Type = type };
        switch (type)
        {
            case GestureActionType.Hotkey:
                if (!TVTouch.Host.Core.Injection.KeyChord.TryParse(v, out _)) return;
                action.Keys = v;
                break;
            case GestureActionType.LaunchApp: action.Path = v; action.Args = _args.Text; break;
            case GestureActionType.OpenUrl:
                if (!GestureActionExecutor.IsSafeUrl(v)) return;
                action.Url = v;
                break;
            case GestureActionType.RunCommand: action.Command = v; break;
            case GestureActionType.BuiltIn: action.BuiltIn = Enum.Parse<BuiltInAction>((string)_builtIn.SelectedItem!); break;
        }
        var map = _rt.Gestures;
        var kind = Enum.Parse<GestureKind>(g);
        if (_editing is not null) map.Bindings.Remove(_editing);
        map.Bindings.RemoveAll(x => x.Gesture == kind);
        map.Bindings.Add(new GestureBinding { Gesture = kind, Action = action });
        _rt.SaveGestures(map);
        _editing = null;
        Rebuild();
    }
}
