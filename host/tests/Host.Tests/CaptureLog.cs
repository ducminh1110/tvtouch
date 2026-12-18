using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using Serilog;
using Serilog.Core;
using Serilog.Events;

namespace TVTouch.Host.Tests;

/// <summary>Bắt mọi sự kiện log trong lúc test (để kiểm tra không lộ bí mật).</summary>
public sealed class CaptureSink : ILogEventSink
{
    public static readonly CaptureSink Instance = new();
    private readonly ConcurrentQueue<string> _lines = new();

    public void Emit(LogEvent logEvent)
    {
        using var w = new StringWriter();
        logEvent.RenderMessage(w);
        foreach (var p in logEvent.Properties) w.Write($" {p.Key}={p.Value}");
        if (logEvent.Exception is not null) w.Write(" " + logEvent.Exception);
        _lines.Enqueue(w.ToString());
    }

    public IReadOnlyList<string> Lines => _lines.ToArray();
}

internal static class TestLogInit
{
    [ModuleInitializer]
    internal static void Init()
    {
        Log.Logger = new LoggerConfiguration().MinimumLevel.Verbose().WriteTo.Sink(CaptureSink.Instance).CreateLogger();
    }
}
