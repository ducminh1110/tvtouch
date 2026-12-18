using TVTouch.Host.Core.Injection;
using static TVTouch.Host.Injection.Linux.EvCodes;

namespace TVTouch.Host.Injection.Linux;

/// <summary>
/// Sinh dãy sự kiện multitouch giao thức type B (thuần tuý, kiểm thử được):
/// ABS_MT_SLOT → ABS_MT_TRACKING_ID (mới khi chạm, −1 khi nhả) → ABS_MT_POSITION_X/Y (+TOUCH_MAJOR, PRESSURE),
/// rồi BTN_TOUCH/BTN_TOOL_FINGER khi số điểm chuyển 0↔&gt;0, ABS_X/ABS_Y giả lập đơn điểm theo điểm cũ nhất, SYN_REPORT.
/// Source: https://www.kernel.org/doc/html/latest/input/multi-touch-protocol.html
/// Toạ độ: px desktop trừ gốc <see cref="Origin"/> (thiết bị phủ toàn bộ desktop ảo).
/// </summary>
public sealed class UinputTouchEncoder
{
    /// <summary>Số khe.</summary>
    public const int Slots = 10;

    private sealed class SlotState { public int SensorId; public int TrackingId; public int X, Y; public long Order; }

    private readonly SlotState?[] _slots = new SlotState?[Slots];
    private int _nextTracking = 1;
    private long _order;
    private int _currentSlot = -1;

    /// <summary>Gốc desktop ảo (px).</summary>
    public (int X, int Y) Origin { get; set; }
    /// <summary>Kích thước vùng thiết bị (px) — khoảng ABS là [0, W−1] × [0, H−1].</summary>
    public (int W, int H) Size { get; set; } = (1920, 1080);
    /// <summary>Số điểm đang chạm.</summary>
    public int ActiveCount => _slots.Count(s => s is not null);

    /// <summary>Quên trạng thái (sau khi tạo lại thiết bị).</summary>
    public void Reset() { Array.Clear(_slots); _currentSlot = -1; }

    /// <summary>Mã hoá một khung.</summary>
    public List<InputEvent> Encode(IReadOnlyList<TouchContact> contacts)
    {
        var ev = new List<InputEvent>();
        int before = ActiveCount;
        foreach (var c in contacts)
        {
            int slot = Find(c.Id);
            switch (c.Phase)
            {
                case ContactPhase.Down:
                case ContactPhase.Update:
                {
                    if (c.Canceled && slot >= 0) { Release(ev, slot); break; }
                    bool isNew = slot < 0;
                    if (isNew)
                    {
                        slot = Free();
                        if (slot < 0) continue;
                        _slots[slot] = new SlotState { SensorId = c.Id, TrackingId = NextTracking(), Order = ++_order, X = int.MinValue, Y = int.MinValue };
                    }
                    var s = _slots[slot]!;
                    int x = Math.Clamp((int)Math.Round(c.X) - Origin.X, 0, Size.W - 1);
                    int y = Math.Clamp((int)Math.Round(c.Y) - Origin.Y, 0, Size.H - 1);
                    if (!isNew && x == s.X && y == s.Y) continue; // kernel lọc giá trị trùng — không cần gửi
                    SelectSlot(ev, slot);
                    if (isNew)
                    {
                        ev.Add(new(EV_ABS, ABS_MT_TRACKING_ID, s.TrackingId));
                        ev.Add(new(EV_ABS, ABS_MT_TOUCH_MAJOR, Math.Max(1, (int)Math.Round(c.ContactSizePx))));
                        ev.Add(new(EV_ABS, ABS_MT_PRESSURE, Math.Clamp(c.Pressure / 4, 0, 255)));
                    }
                    if (x != s.X) ev.Add(new(EV_ABS, ABS_MT_POSITION_X, x));
                    if (y != s.Y) ev.Add(new(EV_ABS, ABS_MT_POSITION_Y, y));
                    s.X = x; s.Y = y;
                    break;
                }
                case ContactPhase.Up:
                    if (slot >= 0) Release(ev, slot);
                    break;
            }
        }
        int after = ActiveCount;
        if (before == 0 && after > 0)
        {
            ev.Add(new(EV_KEY, BTN_TOUCH, 1));
            ev.Add(new(EV_KEY, BTN_TOOL_FINGER, 1));
        }
        else if (before > 0 && after == 0)
        {
            ev.Add(new(EV_KEY, BTN_TOUCH, 0));
            ev.Add(new(EV_KEY, BTN_TOOL_FINGER, 0));
        }
        // Giả lập đơn điểm (ABS_X/ABS_Y) theo điểm cũ nhất còn giữ.
        var primary = _slots.Where(s => s is not null).OrderBy(s => s!.Order).FirstOrDefault();
        if (primary is not null && ev.Count > 0)
        {
            ev.Add(new(EV_ABS, ABS_X, primary.X));
            ev.Add(new(EV_ABS, ABS_Y, primary.Y));
        }
        if (ev.Count > 0) ev.Add(new(EV_SYN, SYN_REPORT, 0));
        return ev;
    }

    private void Release(List<InputEvent> ev, int slot)
    {
        SelectSlot(ev, slot);
        ev.Add(new(EV_ABS, ABS_MT_TRACKING_ID, -1));
        _slots[slot] = null;
    }

    private void SelectSlot(List<InputEvent> ev, int slot)
    {
        if (_currentSlot == slot) return;
        ev.Add(new(EV_ABS, ABS_MT_SLOT, slot));
        _currentSlot = slot;
    }

    private int NextTracking()
    {
        int t = _nextTracking;
        _nextTracking = _nextTracking >= 0xFFFF ? 1 : _nextTracking + 1;
        return t;
    }

    private int Find(int id)
    {
        for (int i = 0; i < Slots; i++) if (_slots[i]?.SensorId == id) return i;
        return -1;
    }

    private int Free()
    {
        for (int i = 0; i < Slots; i++) if (_slots[i] is null) return i;
        return -1;
    }
}
