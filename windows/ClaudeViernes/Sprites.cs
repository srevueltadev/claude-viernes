using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Media.Imaging;

namespace ClaudeViernes;

/// The mascot's animations, rendered from the Mac app's drawing code (windows/tools/export-sprites.sh)
/// into sprite sheets: one per scene, frames in a grid.
public sealed class Sprites
{
    public double Fps { get; private set; } = 15;
    int frameW, frameH, cols;
    readonly Dictionary<string, (int frames, int loopFrom)> scenes = new();
    readonly Dictionary<string, BitmapSource[]> cache = new();

    public static Sprites Load()
    {
        var s = new Sprites();
        using var stream = Resource("sprites/sprites.json");
        using var doc = JsonDocument.Parse(stream);
        var r = doc.RootElement;
        s.Fps = r.GetProperty("fps").GetDouble();
        s.frameW = r.GetProperty("frameW").GetInt32();
        s.frameH = r.GetProperty("frameH").GetInt32();
        s.cols = r.GetProperty("cols").GetInt32();
        foreach (var p in r.GetProperty("scenes").EnumerateObject())
            s.scenes[p.Name] = (p.Value.GetProperty("frames").GetInt32(), p.Value.GetProperty("loopFrom").GetInt32());
        return s;
    }

    public static Stream Resource(string name) =>
        Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? throw new FileNotFoundException(name);

    /// The frame to show `t` seconds into a scene. Scenes loop; "done" plays once, then loops its end.
    public BitmapSource Frame(string key, double t)
    {
        if (!scenes.TryGetValue(key, out var info)) { key = "idle"; info = scenes[key]; }
        var frames = Frames(key);
        int i = Math.Max(0, (int)(t * Fps));
        if (i >= frames.Length)
        {
            int loop = Math.Max(1, frames.Length - info.loopFrom);
            i = info.loopFrom + (i - info.loopFrom) % loop;
        }
        return frames[i];
    }

    BitmapSource[] Frames(string key)
    {
        if (cache.TryGetValue(key, out var f)) return f;
        var sheet = new BitmapImage();
        using (var stream = Resource($"sprites/{key}.png"))
        {
            sheet.BeginInit();
            sheet.CacheOption = BitmapCacheOption.OnLoad;
            sheet.StreamSource = stream;
            sheet.EndInit();
        }
        sheet.Freeze();
        int n = scenes[key].frames;
        f = new BitmapSource[n];
        for (int i = 0; i < n; i++)
        {
            var frame = new CroppedBitmap(sheet, new Int32Rect(i % cols * frameW, i / cols * frameH, frameW, frameH));
            frame.Freeze();
            f[i] = frame;
        }
        cache[key] = f;
        return f;
    }
}
