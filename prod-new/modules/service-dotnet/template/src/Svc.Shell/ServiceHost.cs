using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Http;
using OpenTelemetry.Metrics;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;
using Svc.Core;
using Svc.Orchestration;
using Svc.Shell.Adapters;
using Svc.Shell.Platform;

namespace Svc.Shell;

/// <summary>The composition root: the one place that wires platform, adapters and the use cases together.</summary>
internal static class ServiceHost
{
    public static WebApplication Build(ServiceConfig config, ILedgerLog? log = null)
    {
        ArgumentNullException.ThrowIfNull(config);
        var builder = WebApplication.CreateSlimBuilder();
        ServiceConfig.Isolate(builder);
        builder.Logging.ClearProviders().AddJsonConsole().SetMinimumLevel(config.LogLevel);
        builder.WebHost.ConfigureKestrel(k =>
        {
            k.AddServerHeader = false;
            k.Limits.MaxRequestBodySize = 8192;
            k.Limits.RequestHeadersTimeout = TimeSpan.FromSeconds(10);
            k.Limits.KeepAliveTimeout = TimeSpan.FromSeconds(30);
            k.Listen(System.Net.IPAddress.Parse(config.Host), config.Port);
        });
        builder.Services.Configure<HostOptions>(o => o.ShutdownTimeout = TimeSpan.FromMilliseconds(config.ShutdownTimeoutMs));

        var readiness = new Readiness();
        builder.Services.AddSingleton(_ => new LedgerMetrics(config.Revision));
        builder.Services.AddSingleton(readiness);
        builder.Services.AddSingleton(sp => new PrometheusText(sp.GetRequiredService<LedgerMetrics>().Meter));
        builder.Services.AddSingleton<ILedgerLog>(log ?? new MemoryLog());
        builder.Services.AddSingleton<LedgerService>();

        var otel = builder.Services.AddOpenTelemetry().ConfigureResource(r => r.AddService("<SERVICE>", serviceVersion: config.Revision));
        otel.WithTracing(t =>
        {
            t.AddSource(Telemetry.Name).AddAspNetCoreInstrumentation().AddHttpClientInstrumentation();
            if (config.OtlpEndpoint is not null)
            {
                t.AddOtlpExporter(o => o.Endpoint = config.OtlpEndpoint);
            }
        });
        otel.WithMetrics(m =>
        {
            m.AddMeter(Telemetry.Name);
            if (config.OtlpEndpoint is not null)
            {
                m.AddOtlpExporter(o => o.Endpoint = config.OtlpEndpoint);
            }
        });

        builder.Services.AddHostedService(_ => new DrainOnStop(readiness, config.ShutdownDrainMs));

        var app = builder.Build();
        _ = app.Services.GetRequiredService<PrometheusText>(); // listening BEFORE the first measurement
        _ = app.Services.GetRequiredService<LedgerService>(); // recover NOW: a corrupt journal throws RecoveryException before anything listens
        var logger = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("Svc");
        app.Lifetime.ApplicationStarted.Register(() => Log.Listening(logger, config.Host, config.Port, config.Revision));
        app.Lifetime.ApplicationStopping.Register(() => Log.ShuttingDown(logger, config.ShutdownDrainMs));
        app.UseExceptionHandler(e => e.Run(async ctx =>
        {
            if (ctx.Features.Get<IExceptionHandlerFeature>() is { } f)
            {
                Log.RequestFailed(logger, f.Error);
            }

            ctx.Response.StatusCode = StatusCodes.Status500InternalServerError;
            await ctx.Response.WriteAsync("internal error");
        }));
        Map(app, config, logger);
        return app;
    }

    private static void Map(WebApplication app, ServiceConfig config, ILogger logger)
    {
        app.MapGet("/healthz", () => Results.Text("ok"));
        app.MapGet("/readyz", (Readiness r) => r.IsReady ? Results.Text("ready") : Results.Text("shutting down", statusCode: StatusCodes.Status503ServiceUnavailable));
        app.MapGet("/metrics", (PrometheusText p) => Results.Text(p.Render(), "text/plain; version=0.0.4"));
        app.MapGet("/balance", (LedgerService s) => Results.Json(new { balance_minor = s.Balance }));
        app.MapPost("/deposit", (HttpRequest req, CommandBody body, LedgerService s) => Command(req, body, s, config, logger, CommandKind.Deposit));
        app.MapPost("/withdraw", (HttpRequest req, CommandBody body, LedgerService s) => Command(req, body, s, config, logger, CommandKind.Withdraw));
    }

    private static IResult Command(HttpRequest req, CommandBody body, LedgerService service, ServiceConfig config, ILogger logger, CommandKind kind)
    {
        if (!Authorized(req, config.ApiToken))
        {
            return Results.Text("unauthorized", statusCode: StatusCodes.Status401Unauthorized);
        }

        var outcome = service.Execute(kind, body.Id ?? string.Empty, body.Amount ?? 0);
        if (outcome is Outcome.Rejected or Outcome.Invalid)
        {
            Log.CommandRefused(logger, kind.ToString(), outcome.ToString());
        }

        var status = outcome switch
        {
            Outcome.Applied or Outcome.Duplicate => StatusCodes.Status200OK,
            Outcome.Rejected => StatusCodes.Status409Conflict,
            _ => StatusCodes.Status400BadRequest,
        };
        return Results.Json(new { outcome = OutcomeLabel.Of(outcome), balance_minor = service.Balance }, statusCode: status);
    }

    private static bool Authorized(HttpRequest req, string token)
    {
        var header = req.Headers.Authorization.ToString();
        const string prefix = "Bearer ";
        if (!header.StartsWith(prefix, StringComparison.Ordinal))
        {
            return false;
        }

        var given = SHA256.HashData(Encoding.UTF8.GetBytes(header[prefix.Length..]));
        var wanted = SHA256.HashData(Encoding.UTF8.GetBytes(token));
        return CryptographicOperations.FixedTimeEquals(given, wanted);
    }
}
