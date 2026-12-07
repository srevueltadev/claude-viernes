using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace ClaudeViernes;

public sealed class Options
{
    public bool Always, NoSetup, Expanded, JustInstalled, Update, JustUpdated;
    public string? Dock, Preview, SnapshotDir;

    /// --always        show even while Claude isn't running
    /// --no-setup      run from here, without installing or touching Claude Code's settings
    /// --expanded      keep the pill open
    /// --dock top|bottom, --preview working|waiting|done|..., --snapshot <folder> (render pictures, then quit)
    public static Options Parse(string[] args)
    {
        var o = new Options();
        for (int i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--always": o.Always = true; break;
                case "--no-setup": o.NoSetup = true; break;
                case "--expanded": o.Expanded = true; break;
                case "--installed": o.JustInstalled = true; break;
                case "--update": o.Update = true; break;
                case "--updated": o.JustUpdated = true; break;
                case "--dock" when i + 1 < args.Length: o.Dock = args[++i]; break;
                case "--preview" when i + 1 < args.Length: o.Preview = args[++i]; break;
                case "--snapshot" when i + 1 < args.Length: o.SnapshotDir = args[++i]; break;
            }
        }
        return o;
    }
}

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        // Numbers and times always formatted the same way, whatever Windows' language.
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = System.Globalization.CultureInfo.InvariantCulture;
        System.Globalization.CultureInfo.CurrentCulture = System.Globalization.CultureInfo.InvariantCulture;
        // What Claude Code runs: no window, no output, done in a moment.
        if (args.Length >= 2 && args[0] == "--hook") return Hook.Run(args[1]);
        if (args.Length >= 1 && args[0] == "--statusline") return Hook.StatusLine();
        if (args.Length >= 1 && args[0] == "--connect") { Setup.ConnectHooks(); return 0; }
        if (args.Length >= 1 && args[0] == "--disconnect") { Setup.DisconnectHooks(); return 0; }
        // For the tests: what the update check finds, and typing into whatever window is in front.
        if (args.Length >= 2 && args[0] == "--check-update") return CheckUpdate(args[1]);
        if (args.Length >= 2 && args[0] == "--type") { Thread.Sleep(800); Keyboard.Type(args[1]); return 0; }

        var o = Options.Parse(args);
        if (o.SnapshotDir != null) return Snapshot.Run(o.SnapshotDir);
        if (!Setup.EnsureInstalled(o)) return 0;

        using var single = new Mutex(true, @"Local\ClaudeViernes", out bool first);
        if (!first) return 0;   // already running
        return new TrayApp(o).Run();
    }

    static int CheckUpdate(string outFile)
    {
        try
        {
            var r = Updater.CheckAsync().GetAwaiter().GetResult();
            File.WriteAllText(outFile, r == null ? $"up-to-date {Updater.CurrentLabel}"
                : $"available {r.Tag} {r.Version} {r.Size} {r.Sha256 ?? "no-sha"} {r.Url}");
            return 0;
        }
        catch (Exception e) { File.WriteAllText(outFile, "error " + e.Message); return 1; }
    }
}

/// Renders the pill in its main states to PNGs, without showing anything (for the screenshot tests).
public static class Snapshot
{
    public static int Run(string dir)
    {
        Directory.CreateDirectory(dir);
        var sprites = Sprites.Load();
        var model = new StatusModel();
        var shots = new (string name, Mood mood, string activity, string celebration, bool open, bool top, double t)[]
        {
            ("closed-idle", Mood.Idle, "command", "normal", false, false, 2.0),
            ("closed-working", Mood.Working, "command", "normal", false, false, 1.5),
            ("open-working", Mood.Working, "command", "normal", true, false, 1.5),
            ("open-reading-top", Mood.Working, "read", "normal", true, true, 2.0),
            ("open-waiting", Mood.Waiting, "command", "normal", true, false, 0.6),
            ("open-done-push", Mood.Done, "command", "push", true, false, 1.2),
            ("open-commands", Mood.Working, "command", "normal", true, false, 1.5),
            ("open-stats", Mood.Working, "command", "normal", true, false, 1.5),
            ("open-sessions", Mood.Working, "command", "normal", true, false, 1.5),
            ("open-working-tasks", Mood.Working, "command", "normal", true, false, 1.5),
        };
        foreach (var s in shots)
        {
            model.StartPreview(s.mood, s.activity, s.celebration, 999);
            var scene = model.Scene() with { T = s.t };   // a fixed moment, so pictures are repeatable
            var view = new PillView(sprites);
            view.SetRoundTop(!s.top);
            view.SetExpanded(s.open, false);
            if (s.name == "open-commands")
            {
                view.SetPage(Page.Commands);
                view.SetCommands(CommandCatalog.Load(false, new[] { "deploy" }));
            }
            if (s.name == "open-stats")
            {
                view.SetPage(Page.Stats);
                var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                view.SetStats(new Usage.Plan(34, now + 2 * 3600 + 900, 71, now + 3 * 86400, DateTime.UtcNow),
                              new Context.Info(412_000, 1_000_000, "claude-opus"), new TodayStats.Totals(18_400_000, 27, 4));
            }
            if (s.name == "open-sessions")
            {
                view.SetPage(Page.Sessions);
                var e = StatusModel.Epoch();
                view.SetSessions(new List<SessionChip>
                {
                    new("a", "claude-viernes (main)", Mood.Waiting, e - 300), new("b", "api (feature/login)", Mood.Working, e - 125),
                    new("c", "website", Mood.Done, e - 900), new("d", "notes", Mood.Idle, 0),
                });
            }
            if (s.name == "open-working-tasks") view.SetWork(true, (2, 5, "Adding the stop button"), null);
            if (s.name == "closed-working") view.SetContext(64);
            view.Show(scene);
            var size = s.open ? PillView.OpenSize : PillView.ClosedSize;
            view.Measure(size);
            view.Arrange(new Rect(size));
            view.UpdateLayout();
            var bmp = new RenderTargetBitmap((int)(size.Width * 2), (int)(size.Height * 2), 192, 192, PixelFormats.Pbgra32);
            bmp.Render(view);
            var png = new PngBitmapEncoder();
            png.Frames.Add(BitmapFrame.Create(bmp));
            using var file = File.Create(Path.Combine(dir, s.name + ".png"));
            png.Save(file);
        }
        return 0;
    }
}
