namespace Svc.Orchestration;

/// <summary>The journal holds an entry the rules refuse, so the state cannot be rebuilt and the service must not start.</summary>
public sealed class RecoveryException : Exception
{
    public RecoveryException()
    {
    }

    public RecoveryException(string message)
        : base(message)
    {
    }

    public RecoveryException(string message, Exception innerException)
        : base(message, innerException)
    {
    }
}
