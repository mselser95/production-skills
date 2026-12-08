using Svc.Orchestration;

namespace Svc.Shell.Platform;

/// <summary>What a fatal boot error means to the process: the exit code and the line for stderr. Anything else is not a boot failure.</summary>
internal static class BootFailure
{
    public const int ConfigExit = 2;
    public const int RecoveryExit = 3;

    public static (int Code, string Message)? Of(Exception e) => e switch
    {
        ConfigException => (ConfigExit, $"config error: {e.Message}"),
        RecoveryException => (RecoveryExit, $"recovery error: {e.Message}"),
        _ => null,
    };
}
