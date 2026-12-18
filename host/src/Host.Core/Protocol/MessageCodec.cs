using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace TVTouch.Host.Core.Protocol;

/// <summary>
/// Tuần tự hoá tin JSON (camelCase, bỏ qua khoá lạ). Tin có <c>type</c> lạ trả về <see cref="UnknownMessage"/>.
/// </summary>
public static class MessageCodec
{
    /// <summary>Tuỳ chọn JSON dùng chung.</summary>
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DictionaryKeyPolicy = JsonNamingPolicy.CamelCase,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
        PropertyNameCaseInsensitive = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    };

    private static readonly Dictionary<string, Type> Registry = new()
    {
        [SessionInitMessage.TypeName] = typeof(SessionInitMessage),
        [SessionInitAckMessage.TypeName] = typeof(SessionInitAckMessage),
        [KeyConfirmMessage.TypeName] = typeof(KeyConfirmMessage),
        [PairPendingMessage.TypeName] = typeof(PairPendingMessage),
        [PairCompleteMessage.TypeName] = typeof(PairCompleteMessage),
        [HelloMessage.TypeName] = typeof(HelloMessage),
        [HelloAckMessage.TypeName] = typeof(HelloAckMessage),
        [SelectDisplayMessage.TypeName] = typeof(SelectDisplayMessage),
        [CalibStartMessage.TypeName] = typeof(CalibStartMessage),
        [CalibShowMessage.TypeName] = typeof(CalibShowMessage),
        [CalibShownMessage.TypeName] = typeof(CalibShownMessage),
        [CalibResultMessage.TypeName] = typeof(CalibResultMessage),
        [CalibHideMessage.TypeName] = typeof(CalibHideMessage),
        [ConfigMessage.TypeName] = typeof(ConfigMessage),
        [StateMessage.TypeName] = typeof(StateMessage),
        [DisplayChangedMessage.TypeName] = typeof(DisplayChangedMessage),
        [PingMessage.TypeName] = typeof(PingMessage),
        [PongMessage.TypeName] = typeof(PongMessage),
        [StatsMessage.TypeName] = typeof(StatsMessage),
        [ByeMessage.TypeName] = typeof(ByeMessage),
        [ErrorMessage.TypeName] = typeof(ErrorMessage),
    };

    /// <summary>Danh sách type đã biết.</summary>
    public static IReadOnlyCollection<string> KnownTypes => Registry.Keys;

    /// <summary>Tuần tự hoá tin ra JSON UTF-8.</summary>
    public static byte[] Serialize(WireMessage message)
        => JsonSerializer.SerializeToUtf8Bytes(message, message.GetType(), Options);

    /// <summary>Tuần tự hoá ra chuỗi (để test/log).</summary>
    public static string SerializeToString(WireMessage message) => Encoding.UTF8.GetString(Serialize(message));

    /// <summary>
    /// Phân tích JSON. Ném <see cref="JsonException"/> nếu JSON hỏng, thiếu <c>type</c> hoặc sai kiểu trường.
    /// Type lạ ⇒ <see cref="UnknownMessage"/>.
    /// </summary>
    public static WireMessage Parse(ReadOnlySpan<byte> json)
    {
        var reader = new Utf8JsonReader(json);
        using var doc = JsonDocument.ParseValue(ref reader);
        if (doc.RootElement.ValueKind != JsonValueKind.Object ||
            !doc.RootElement.TryGetProperty("type", out var t) || t.ValueKind != JsonValueKind.String)
            throw new JsonException("Missing type");
        string type = t.GetString()!;
        if (!Registry.TryGetValue(type, out var clr))
        {
            var unk = new UnknownMessage(type);
            if (doc.RootElement.TryGetProperty("id", out var id) && id.TryGetInt64(out var idv)) unk.Id = idv;
            return unk;
        }
        return (WireMessage)(doc.RootElement.Deserialize(clr, Options) ?? throw new JsonException("Null message"));
    }

    /// <summary>Phân tích và ép kiểu; ném <see cref="JsonException"/> nếu type khác mong đợi.</summary>
    public static T Parse<T>(ReadOnlySpan<byte> json) where T : WireMessage
        => Parse(json) as T ?? throw new JsonException($"Expected {typeof(T).Name}");
}
