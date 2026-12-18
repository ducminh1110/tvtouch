using System.Text;

namespace TVTouch.Host.Core.Injection;

/// <summary>Phím bổ trợ. <see cref="Meta"/> = Win (Windows) / Cmd (macOS) / Super (Linux).</summary>
[Flags]
public enum KeyModifiers
{
    /// <summary>Không.</summary>
    None = 0,
    /// <summary>Ctrl.</summary>
    Ctrl = 1,
    /// <summary>Alt / Option.</summary>
    Alt = 2,
    /// <summary>Shift.</summary>
    Shift = 4,
    /// <summary>Win / Cmd / Super.</summary>
    Meta = 8,
}

/// <summary>Phím trung lập nền tảng.</summary>
public enum Key
{
    None,
    A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
    D0, D1, D2, D3, D4, D5, D6, D7, D8, D9,
    F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
    Tab, Enter, Escape, Space, Backspace, Delete, Up, Down, Left, Right, Home, End, PageUp, PageDown,
    Equal, Minus,
}

/// <summary>Tổ hợp phím, ví dụ <c>Meta+Tab</c>, <c>Ctrl+Up</c>, <c>Ctrl+Equal</c>.</summary>
public sealed record KeyChord(KeyModifiers Modifiers, Key Key)
{
    /// <summary>Phân tích chuỗi "Ctrl+Alt+T", không phân biệt hoa thường. Bí danh: Win/Cmd/Super/Command=Meta, Option=Alt, Plus=Equal, Esc=Escape, Return=Enter.</summary>
    public static bool TryParse(string? text, out KeyChord? chord)
    {
        chord = null;
        if (string.IsNullOrWhiteSpace(text)) return false;
        var mods = KeyModifiers.None;
        var key = Key.None;
        foreach (var raw in text.Split('+', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            var t = raw.ToLowerInvariant();
            switch (t)
            {
                case "ctrl" or "control": mods |= KeyModifiers.Ctrl; continue;
                case "alt" or "option" or "opt": mods |= KeyModifiers.Alt; continue;
                case "shift": mods |= KeyModifiers.Shift; continue;
                case "meta" or "win" or "windows" or "cmd" or "command" or "super": mods |= KeyModifiers.Meta; continue;
            }
            if (key != Key.None) return false;
            key = t switch
            {
                "plus" or "=" or "equal" or "equals" => Key.Equal,
                "minus" or "-" => Key.Minus,
                "esc" => Key.Escape,
                "return" => Key.Enter,
                "del" => Key.Delete,
                "pgup" => Key.PageUp,
                "pgdn" => Key.PageDown,
                _ when t.Length == 1 && char.IsAsciiDigit(t[0]) => Key.D0 + (t[0] - '0'),
                _ => Enum.TryParse<Key>(raw, true, out var k) && Enum.IsDefined(k) ? k : Key.None,
            };
            if (key == Key.None) return false;
        }
        if (key == Key.None && mods == KeyModifiers.None) return false;
        chord = new KeyChord(mods, key);
        return true;
    }

    /// <summary>Phân tích, ném nếu sai.</summary>
    public static KeyChord Parse(string text) => TryParse(text, out var c) ? c! : throw new FormatException($"Invalid key chord '{text}'");

    /// <inheritdoc />
    public override string ToString()
    {
        var sb = new StringBuilder();
        if (Modifiers.HasFlag(KeyModifiers.Ctrl)) sb.Append("Ctrl+");
        if (Modifiers.HasFlag(KeyModifiers.Alt)) sb.Append("Alt+");
        if (Modifiers.HasFlag(KeyModifiers.Shift)) sb.Append("Shift+");
        if (Modifiers.HasFlag(KeyModifiers.Meta)) sb.Append("Meta+");
        if (Key != Key.None) sb.Append(Key.ToString());
        else if (sb.Length > 0) sb.Length--;
        return sb.ToString();
    }
}
