using System.Buffers.Binary;
using System.Runtime.InteropServices;

namespace TVTouch.Host.Injection.Linux;

/// <summary>Một sự kiện (type, code, value) — thời gian để 0, kernel tự gán.</summary>
public readonly record struct InputEvent(ushort Type, ushort Code, int Value)
{
    /// <summary>Kích thước struct input_event: timeval (2 × long) + u16 + u16 + s32 (24 byte trên 64-bit, 16 trên 32-bit).</summary>
    public static int Size => 2 * IntPtr.Size + 8;

    /// <inheritdoc />
    public override string ToString() => $"{Type}:{Code:x}={Value}";

    /// <summary>Tuần tự hoá dãy sự kiện thành bộ đệm cho write().</summary>
    public static byte[] Serialize(IReadOnlyList<InputEvent> events)
    {
        int size = Size;
        var buf = new byte[events.Count * size];
        for (int i = 0; i < events.Count; i++)
        {
            var span = buf.AsSpan(i * size + 2 * IntPtr.Size);
            BinaryPrimitives.WriteUInt16LittleEndian(span, events[i].Type);
            BinaryPrimitives.WriteUInt16LittleEndian(span[2..], events[i].Code);
            BinaryPrimitives.WriteInt32LittleEndian(span[4..], events[i].Value);
        }
        return buf;
    }
}
