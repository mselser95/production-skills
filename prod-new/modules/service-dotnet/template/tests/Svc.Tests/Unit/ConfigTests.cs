// verifies: units_ledger/refuses_bad_config, units_ledger/recovery_rebuild_from_log
using Microsoft.Extensions.Logging;
using Svc.Orchestration;
using Svc.Shell.Platform;

namespace Svc.Tests.Unit;

public class ConfigTests
{
    private static Dictionary<string, string?> Env(params (string, string)[] kv)
    {
        var d = new Dictionary<string, string?> { ["SVC_API_TOKEN"] = "0123456789abcdef" };
        foreach (var (k, v) in kv)
        {
            d[k] = v;
        }

        return d;
    }

    [Fact]
    public void Defaults_and_overrides()
    {
        var c = ServiceConfig.Load(Env());
        Assert.Equal(("127.0.0.1", 8080, "dev", LogLevel.Information, 2000, 10000), (c.Host, c.Port, c.Revision, c.LogLevel, c.ShutdownDrainMs, c.ShutdownTimeoutMs));
        Assert.Null(c.OtlpEndpoint);
        var o = ServiceConfig.Load(Env(("SVC_PORT", "0"), ("SVC_LOG_LEVEL", "Warning"), ("SHUTDOWN_DRAIN_MS", "0"), ("SVC_OTLP_ENDPOINT", "http://collector:4317")));
        Assert.Equal((0, LogLevel.Warning, 0, "collector"), (o.Port, o.LogLevel, o.ShutdownDrainMs, o.OtlpEndpoint!.Host));
    }

    [Theory]
    [InlineData("SVC_PORT", "70000")]
    [InlineData("SVC_PORT", "-1")]
    [InlineData("SVC_PORT", "80x")]
    [InlineData("SVC_LOG_LEVEL", "loud")]
    [InlineData("SVC_LOG_LEVEL", "42")]
    [InlineData("SHUTDOWN_TIMEOUT_MS", "7")]
    [InlineData("SVC_REVISION", "has space")]
    [InlineData("SVC_OTLP_ENDPOINT", "ftp://x")]
    [InlineData("SVC_API_TOKEN", "short")]
    public void A_bad_value_is_refused_naming_the_variable_and_never_the_value(string key, string value)
    {
        var e = Assert.Throws<ConfigException>(() => ServiceConfig.Load(Env((key, value))));
        Assert.Contains(key, e.Message, StringComparison.Ordinal);
        Assert.DoesNotContain(value, e.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void A_drain_that_does_not_fit_in_the_shutdown_timeout_is_refused()
    {
        var e = Assert.Throws<ConfigException>(() => ServiceConfig.Load(Env(("SHUTDOWN_DRAIN_MS", "30000"), ("SHUTDOWN_TIMEOUT_MS", "1000"))));
        Assert.Contains("SHUTDOWN_DRAIN_MS", e.Message, StringComparison.Ordinal);
        Assert.Throws<ConfigException>(() => ServiceConfig.Load(Env(("SHUTDOWN_DRAIN_MS", "1000"), ("SHUTDOWN_TIMEOUT_MS", "1000"))));
        Assert.Equal(999, ServiceConfig.Load(Env(("SHUTDOWN_DRAIN_MS", "999"), ("SHUTDOWN_TIMEOUT_MS", "1000"))).ShutdownDrainMs);
    }

    [Fact]
    public void The_token_is_required()
    {
        var e = Assert.Throws<ConfigException>(() => ServiceConfig.Load(new Dictionary<string, string?>()));
        Assert.Contains("SVC_API_TOKEN", e.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void A_config_error_exits_2_and_a_recovery_error_exits_3_each_with_its_own_stderr_line()
    {
        Assert.Equal((2, "config error: bad"), BootFailure.Of(new ConfigException("bad")));
        Assert.Equal((3, "recovery error: entry 1"), BootFailure.Of(new RecoveryException("entry 1")));
        Assert.Null(BootFailure.Of(new InvalidOperationException("other")));
    }
}
