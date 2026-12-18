using TVTouch.Host.Core.Injection;
using static TVTouch.Host.Injection.Windows.Win32;

namespace TVTouch.Host.Injection.Windows;

/// <summary>
/// Dựng mảng <see cref="POINTER_TOUCH_INFO"/> cho một lời gọi <c>InjectTouchInput</c> (thuần tuý, kiểm thử được trên Linux).
/// Quy tắc (Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-injecttouchinput):
/// <list type="bullet">
/// <item>Mảng biểu diễn MỌI điểm đang chạm trên desktop ⇒ điểm đang giữ nhưng không có trong khung được thêm UPDATE tại vị trí cũ.</item>
/// <item>Down = DOWN|INRANGE|INCONTACT; Update = UPDATE|INRANGE|INCONTACT; Up = UP (|CANCELED khi huỷ).</item>
/// <item>Khi UP, ptPixelLocation phải bằng vị trí của khung UPDATE trước ⇒ dùng vị trí đã tiêm gần nhất.</item>
/// <item>Toạ độ phải nằm trong desktop ⇒ kẹp vào <see cref="Bounds"/>.</item>
/// </list>
/// pointerId được cấp theo khe 0..<see cref="MaxContacts"/>-1 (id của Sensor là 0..255).
/// </summary>
internal sealed class TouchFrameBuilder
{
    /// <summary>Số điểm tối đa (InitializeTouchInjection maxCount).</summary>
    public const int MaxContacts = 10;
    /// <summary>Áp lực mặc định (0..1024).</summary>
    public const uint DefaultPressure = 512;

    private sealed class Slot
    {
        public int SensorId;
        public int X, Y;
        public RECT Rect;
        public uint Pressure;
    }

    private readonly Slot?[] _slots = new Slot?[MaxContacts];

    /// <summary>Vùng desktop ảo (px vật lý) để kẹp toạ độ: (left, top, right-exclusive, bottom-exclusive).</summary>
    public (int Left, int Top, int Right, int Bottom) Bounds { get; set; } = (int.MinValue / 2, int.MinValue / 2, int.MaxValue / 2, int.MaxValue / 2);

    /// <summary>Số điểm đang chạm.</summary>
    public int ActiveCount => _slots.Count(s => s is not null);

    /// <summary>Bỏ mọi trạng thái (sau lỗi tiêm hoặc WM_DISPLAYCHANGE — hệ thống đã huỷ hết điểm).</summary>
    public void Reset() => Array.Clear(_slots);

    /// <summary>Dựng khung. Trả mảng rỗng nếu không có gì để gửi.</summary>
    public POINTER_TOUCH_INFO[] Build(IReadOnlyList<TouchContact> contacts)
    {
        var entries = new Dictionary<int, POINTER_TOUCH_INFO>();
        var freed = new List<int>();

        // Điểm trùng id trong một khung: điểm sau thắng (nhưng Up luôn thắng).
        var bySensor = new Dictionary<int, TouchContact>();
        foreach (var c in contacts)
        {
            if (bySensor.TryGetValue(c.Id, out var prev) && prev.Phase == ContactPhase.Up) continue;
            bySensor[c.Id] = c;
        }

        foreach (var c in bySensor.Values)
        {
            int slot = FindSlot(c.Id);
            switch (c.Phase)
            {
                case ContactPhase.Down:
                case ContactPhase.Update:
                {
                    bool isNew = slot < 0;
                    if (isNew)
                    {
                        slot = FreeSlot();
                        if (slot < 0) continue; // quá 10 điểm: bỏ qua điểm thừa
                        _slots[slot] = new Slot { SensorId = c.Id };
                    }
                    var s = _slots[slot]!;
                    s.X = ClampX(c.X);
                    s.Y = ClampY(c.Y);
                    s.Rect = ContactRect(s.X, s.Y, c.ContactSizePx);
                    s.Pressure = (uint)Math.Clamp(c.Pressure, 0, 1024);
                    if (!isNew && c.Canceled)
                    {
                        // Huỷ kèm UPDATE hợp lệ theo tài liệu; rồi coi như đã nhả.
                        entries[slot] = Make(slot, s, POINTER_FLAG_UPDATE | POINTER_FLAG_CANCELED);
                        freed.Add(slot);
                        break;
                    }
                    uint flags = isNew
                        ? POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT
                        : POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
                    entries[slot] = Make(slot, s, flags);
                    break;
                }
                case ContactPhase.Up:
                {
                    if (slot < 0) continue; // Up cho điểm chưa từng xuống: bỏ
                    var s = _slots[slot]!;
                    uint flags = POINTER_FLAG_UP | (c.Canceled ? POINTER_FLAG_CANCELED : 0);
                    entries[slot] = Make(slot, s, flags); // vị trí = vị trí đã tiêm gần nhất
                    freed.Add(slot);
                    break;
                }
            }
        }

        // Điểm đang giữ nhưng không có trong khung: UPDATE tại chỗ.
        for (int i = 0; i < MaxContacts; i++)
        {
            if (_slots[i] is { } s && !entries.ContainsKey(i))
                entries[i] = Make(i, s, POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT);
        }
        foreach (var f in freed) _slots[f] = null;
        return entries.OrderBy(e => e.Key).Select(e => e.Value).ToArray();
    }

    private POINTER_TOUCH_INFO Make(int slot, Slot s, uint flags) => new()
    {
        pointerInfo = new POINTER_INFO
        {
            pointerType = PT_TOUCH,
            pointerId = (uint)slot,
            pointerFlags = flags,
            ptPixelLocation = new POINT { x = s.X, y = s.Y },
        },
        touchFlags = TOUCH_FLAG_NONE,
        touchMask = TOUCH_MASK_CONTACTAREA | TOUCH_MASK_PRESSURE,
        rcContact = s.Rect,
        orientation = 0,
        pressure = (flags & POINTER_FLAG_UP) != 0 ? 0 : s.Pressure,
    };

    private RECT ContactRect(int x, int y, double sizePx)
    {
        int half = Math.Max(1, (int)Math.Round(Math.Max(2, sizePx) / 2));
        return new RECT
        {
            left = Math.Max(Bounds.Left, x - half),
            top = Math.Max(Bounds.Top, y - half),
            right = Math.Min(Bounds.Right - 1, x + half),
            bottom = Math.Min(Bounds.Bottom - 1, y + half),
        };
    }

    private int ClampX(double x) => (int)Math.Clamp(Math.Round(x), Bounds.Left, Bounds.Right - 1);
    private int ClampY(double y) => (int)Math.Clamp(Math.Round(y), Bounds.Top, Bounds.Bottom - 1);

    private int FindSlot(int sensorId)
    {
        for (int i = 0; i < MaxContacts; i++) if (_slots[i]?.SensorId == sensorId) return i;
        return -1;
    }

    private int FreeSlot()
    {
        for (int i = 0; i < MaxContacts; i++) if (_slots[i] is null) return i;
        return -1;
    }
}
