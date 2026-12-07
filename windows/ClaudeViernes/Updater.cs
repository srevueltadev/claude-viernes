using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace ClaudeViernes;

/// Checks GitHub for a newer Claude Viernes for Windows (releases tagged windows-vX.Y.Z) and, when you say so,
/// downloads it, checks it against the SHA-256 in the release notes, and lets the new copy replace this one.
public static class Updater
{
    public const string Repo = "srevueltadev/claude-viernes";

    public sealed record Release(Version Version, string Tag, string Name, string Url, long Size, string? Sha256);

    public static Version Current =>
        Version.TryParse(Environment.GetEnvironmentVariable("CLAUDE_VIERNES_PRETEND_VERSION"), out var pretend) ? pretend   // for testing the update path
        : Assembly.GetExecutingAssembly().GetName().Version is Version v ? new Version(v.Major, v.Minor, Math.Max(0, v.Build)) : new Version(0, 0, 0);

    public static string CurrentLabel => $"{Current.Major}.{Current.Minor}.{Current.Build}";

    static readonly HttpClient Http = MakeClient();

    static HttpClient MakeClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(60) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"ClaudeViernes-Windows/{CurrentLabel}");
        c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return c;
    }

    /// The newest Windows release newer than this one, or null when up to date.
    public static async Task<Release?> CheckAsync()
    {
        var json = await Http.GetStringAsync($"https://api.github.com/repos/{Repo}/releases?per_page=30");
        using var doc = JsonDocument.Parse(json);
        Release? best = null;
        foreach (var r in doc.RootElement.EnumerateArray())
        {
            if (r.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True) continue;
            var tag = r.GetProperty("tag_name").GetString() ?? "";
            var m = Regex.Match(tag, @"^windows-v(\d+)\.(\d+)\.(\d+)");
            if (!m.Success) continue;
            var v = new Version(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value));
            if (v <= Current || (best != null && v <= best.Version)) continue;
            var asset = r.GetProperty("assets").EnumerateArray()
                .FirstOrDefault(a => a.GetProperty("name").GetString() == "ClaudeViernes.exe");
            if (asset.ValueKind != JsonValueKind.Object) continue;
            var body = r.TryGetProperty("body", out var b) ? b.GetString() ?? "" : "";
            var sha = Regex.Match(body, @"SHA-256[^`]*`([0-9a-fA-F]{64})`");
            best = new Release(v, tag, r.TryGetProperty("name", out var n) ? n.GetString() ?? tag : tag,
                asset.GetProperty("browser_download_url").GetString() ?? "", asset.GetProperty("size").GetInt64(),
                sha.Success ? sha.Groups[1].Value.ToLowerInvariant() : null);
        }
        return best;
    }

    /// Downloads the new ClaudeViernes.exe and checks it. Returns its path.
    public static async Task<string> DownloadAsync(Release r)
    {
        var dir = Path.Combine(Path.GetTempPath(), "ClaudeViernes-update");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "ClaudeViernes.exe");
        using (var stream = await Http.GetStreamAsync(r.Url))
        using (var file = File.Create(path))
            await stream.CopyToAsync(file);
        var info = new FileInfo(path);
        if (r.Size > 0 && info.Length != r.Size) throw new InvalidDataException("The download was incomplete.");
        if (r.Sha256 != null)
        {
            using var fs = File.OpenRead(path);
            var hash = Convert.ToHexString(SHA256.HashData(fs)).ToLowerInvariant();
            if (hash != r.Sha256) throw new InvalidDataException("The download doesn't match the release's SHA-256.");
        }
        return path;
    }

    /// Starts the downloaded copy, which replaces the installed one and restarts (see Setup.EnsureInstalled).
    public static void Install(string downloaded) =>
        Process.Start(new ProcessStartInfo(downloaded, "--update") { UseShellExecute = false });

    /// Once a day at most.
    public static bool Due
    {
        get
        {
            if (!Settings.Get("CheckForUpdates", true)) return false;
            return !long.TryParse(Settings.GetString("LastUpdateCheck", ""), out var t)
                || DateTime.UtcNow - new DateTime(t, DateTimeKind.Utc) > TimeSpan.FromHours(24);
        }
    }

    public static void MarkChecked() => Settings.SetString("LastUpdateCheck", DateTime.UtcNow.Ticks.ToString());
}
