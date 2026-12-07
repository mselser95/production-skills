using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Svc.Orchestration;
using Svc.Shell;
using Svc.Shell.Platform;

namespace Svc.Tests.Http;

/// <summary>A real Kestrel on a loopback port 0; no test host, no mocking of the pipeline.</summary>
internal sealed class Harness : IAsyncDisposable
{
    public const string Valid = "valid";

    private static readonly string Credential = new('q', 16);

    private Harness(WebApplication app, HttpClient client)
    {
        App = app;
        Client = client;
    }

    public WebApplication App { get; }

    public HttpClient Client { get; }

    public static async Task<Harness> StartAsync(int drainMs = 0, ILedgerLog? log = null)
    {
        var config = new ServiceConfig("127.0.0.1", 0, Credential, "test", Microsoft.Extensions.Logging.LogLevel.None, drainMs, 5000, null);
        var app = ServiceHost.Build(config, log);
        await app.StartAsync();
        var address = app.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!.Addresses.First();
        return new Harness(app, new HttpClient { BaseAddress = new Uri(address) });
    }

    public HttpRequestMessage Post(string path, string json, string? token = Valid)
    {
        var req = new HttpRequestMessage(HttpMethod.Post, path) { Content = new StringContent(json, System.Text.Encoding.UTF8, "application/json") };
        if (token is not null)
        {
            req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + (token == Valid ? Credential : token));
        }

        return req;
    }

    public async ValueTask DisposeAsync()
    {
        Client.Dispose();
        await App.DisposeAsync();
    }
}
