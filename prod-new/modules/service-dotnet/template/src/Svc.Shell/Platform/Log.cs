using Microsoft.Extensions.Logging;

namespace Svc.Shell.Platform;

/// <summary>Source-generated log methods: no boxing, no string formatting when the level is off, fixed event names.</summary>
internal static partial class Log
{
    [LoggerMessage(EventId = 1, Level = LogLevel.Information, Message = "listening host={Host} port={Port} revision={Revision}")]
    public static partial void Listening(ILogger logger, string host, int port, string revision);

    [LoggerMessage(EventId = 2, Level = LogLevel.Information, Message = "shutdown requested: not ready, draining {DrainMs} ms")]
    public static partial void ShuttingDown(ILogger logger, int drainMs);

    [LoggerMessage(EventId = 3, Level = LogLevel.Warning, Message = "command refused command={Command} outcome={Outcome}")]
    public static partial void CommandRefused(ILogger logger, string command, string outcome);

    [LoggerMessage(EventId = 4, Level = LogLevel.Error, Message = "request failed")]
    public static partial void RequestFailed(ILogger logger, Exception exception);
}
