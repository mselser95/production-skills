using Svc.Orchestration;
using Svc.Shell;
using Svc.Shell.Platform;

// `--healthcheck` is the container HEALTHCHECK: the chiseled image has no shell and no curl.
if (args is ["--healthcheck"])
{
    using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(2) };
    try
    {
        var port = ServiceConfig.ProbePort();
        using var response = await client.GetAsync(new Uri($"http://127.0.0.1:{port}/healthz"));
        return response.IsSuccessStatusCode ? 0 : 1;
    }
    catch (HttpRequestException)
    {
        return 1;
    }
    catch (TaskCanceledException)
    {
        return 1;
    }
}

try
{
    var app = ServiceHost.Build(ServiceConfig.FromEnvironment());
    await app.RunAsync();
    return 0;
}
catch (ConfigException e)
{
    await Console.Error.WriteLineAsync($"config error: {e.Message}");
    return 2;
}
catch (RecoveryException e)
{
    await Console.Error.WriteLineAsync($"recovery error: {e.Message}");
    return 3;
}
