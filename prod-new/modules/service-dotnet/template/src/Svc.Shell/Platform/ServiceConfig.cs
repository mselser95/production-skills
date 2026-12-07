using Microsoft.Extensions.Logging;

namespace Svc.Shell.Platform;

/// <summary>The one place the process environment is read. A rejected value is never echoed back.</summary>
internal sealed record ServiceConfig(
    string Host,
    int Port,
    string ApiToken,
    string Revision,
    LogLevel LogLevel,
    int ShutdownDrainMs,
    int ShutdownTimeoutMs,
    Uri? OtlpEndpoint)
{
    public static readonly IReadOnlyList<string> Keys =
    [
        "SVC_HOST", "SVC_PORT", "SVC_API_TOKEN", "SVC_REVISION", "SVC_LOG_LEVEL",
        "SHUTDOWN_DRAIN_MS", "SHUTDOWN_TIMEOUT_MS", "SVC_OTLP_ENDPOINT",
    ];

    public static ServiceConfig FromEnvironment()
    {
        var values = new Dictionary<string, string?>(StringComparer.Ordinal);
        foreach (var key in Keys)
        {
#pragma warning disable RS0030 // the single sanctioned environment read
            values[key] = Environment.GetEnvironmentVariable(key);
#pragma warning restore RS0030
        }

        return Load(values);
    }

    /// <summary>
    /// The slim builder still binds environment variables and appsettings into Kestrel and Logging sections:
    /// drop every source so this class stays the only reader (the listener and levels are set in code).
    /// </summary>
    public static void Isolate(WebApplicationBuilder builder)
    {
        ArgumentNullException.ThrowIfNull(builder);
        builder.Configuration.Sources.Clear();
    }

    /// <summary>The port the container health probe dials: SVC_PORT, else the default.</summary>
    public static string ProbePort()
    {
#pragma warning disable RS0030 // the single sanctioned environment read
        return Environment.GetEnvironmentVariable("SVC_PORT") is { Length: > 0 } p ? p : "8080";
#pragma warning restore RS0030
    }

    public static ServiceConfig Load(IReadOnlyDictionary<string, string?> env)
    {
        ArgumentNullException.ThrowIfNull(env);
        var token = Get(env, "SVC_API_TOKEN") ?? throw new ConfigException("SVC_API_TOKEN is required");
        if (token.Length < 16)
        {
            throw new ConfigException("SVC_API_TOKEN must be at least 16 characters");
        }

        var revision = Get(env, "SVC_REVISION") ?? "dev";
        if (!Core.LedgerRules.IsValidId(revision))
        {
            throw new ConfigException("SVC_REVISION must be 1-64 characters of [A-Za-z0-9_.-]");
        }

        var level = LogLevel.Information;
        var levelText = Get(env, "SVC_LOG_LEVEL");
        if (levelText is not null && (!Enum.TryParse(levelText, ignoreCase: false, out level) || !Enum.IsDefined(level)))
        {
            throw new ConfigException("SVC_LOG_LEVEL must be a LogLevel name (Trace..Critical, None)");
        }

        Uri? otlp = null;
        var otlpText = Get(env, "SVC_OTLP_ENDPOINT");
        if (otlpText is not null && (!Uri.TryCreate(otlpText, UriKind.Absolute, out otlp) || otlp.Scheme is not ("http" or "https")))
        {
            throw new ConfigException("SVC_OTLP_ENDPOINT must be an absolute http(s) URL");
        }

        var drain = Int(env, "SHUTDOWN_DRAIN_MS", 2000, 0, 30000);
        var timeout = Int(env, "SHUTDOWN_TIMEOUT_MS", 10000, 1000, 120000);
        if (drain >= timeout)
        {
            throw new ConfigException("SHUTDOWN_DRAIN_MS must be lower than SHUTDOWN_TIMEOUT_MS");
        }

        return new ServiceConfig(
            Host: Get(env, "SVC_HOST") ?? "127.0.0.1",
            Port: Int(env, "SVC_PORT", 8080, 0, 65535),
            ApiToken: token,
            Revision: revision,
            LogLevel: level,
            ShutdownDrainMs: drain,
            ShutdownTimeoutMs: timeout,
            OtlpEndpoint: otlp);
    }

    private static string? Get(IReadOnlyDictionary<string, string?> env, string key) =>
        env.TryGetValue(key, out var v) && !string.IsNullOrEmpty(v) ? v : null;

    private static int Int(IReadOnlyDictionary<string, string?> env, string key, int fallback, int min, int max)
    {
        var text = Get(env, key);
        if (text is null)
        {
            return fallback;
        }

        if (!int.TryParse(text, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out var n) || n < min || n > max)
        {
            throw new ConfigException($"{key} must be an integer in [{min}, {max}]");
        }

        return n;
    }
}
