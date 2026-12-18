using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Threading;
using TVTouch.Host.App.Localization;

namespace TVTouch.Host.App.UI;

/// <summary>Hộp thoại chấp thuận ghép đôi bằng mã: "Cho phép iPhone «tên» điều khiển máy này?".</summary>
public static class ApprovalDialog
{
    /// <summary>Hỏi người dùng; huỷ/hết giờ = từ chối.</summary>
    public static Task<bool> AskAsync(Window? owner, string deviceName, CancellationToken ct)
    {
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        Dispatcher.UIThread.Post(() =>
        {
            var allow = new Button { Content = L.Allow, IsDefault = true, MinWidth = 110 };
            var deny = new Button { Content = L.Deny, IsCancel = true, MinWidth = 110 };
            var win = new Window
            {
                Title = L.ApproveTitle,
                Width = 460, SizeToContent = SizeToContent.Height,
                CanResize = false, Topmost = true,
                WindowStartupLocation = owner is { IsVisible: true } ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
                Content = new StackPanel
                {
                    Margin = new Thickness(24), Spacing = 18,
                    Children =
                    {
                        new TextBlock { Text = L.F("ApproveText", deviceName), TextWrapping = Avalonia.Media.TextWrapping.Wrap, FontSize = 16 },
                        new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, HorizontalAlignment = HorizontalAlignment.Right, Children = { deny, allow } },
                    },
                },
            };
            allow.Click += (_, _) => { tcs.TrySetResult(true); win.Close(); };
            deny.Click += (_, _) => { tcs.TrySetResult(false); win.Close(); };
            win.Closed += (_, _) => tcs.TrySetResult(false);
            ct.Register(() => Dispatcher.UIThread.Post(() => { tcs.TrySetResult(false); win.Close(); }));
            win.Show();
            win.Activate();
        });
        return tcs.Task;
    }
}
