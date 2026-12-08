package service.shell;

import java.util.Map;
import org.jspecify.annotations.Nullable;
import service.orchestration.LedgerService;

/**
 * The ONLY place the process environment is read. A bad value names the variable and never echoes
 * the rejected value.
 */
public record Config(
    String host,
    int port,
    String revision,
    @Nullable String otlpEndpoint,
    long drainMillis,
    long shutdownMillis,
    int idempotencyWindow) {

  public static final String ENV_HOST = "SVC_HOST";
  public static final String ENV_PORT = "SVC_PORT";
  public static final String ENV_REVISION = "SVC_REVISION";
  public static final String ENV_OTLP = "OTEL_EXPORTER_OTLP_ENDPOINT";
  public static final String ENV_DRAIN = "SVC_DRAIN_MILLIS";
  public static final String ENV_SHUTDOWN = "SVC_SHUTDOWN_MILLIS";
  public static final String ENV_WINDOW = "SVC_IDEMPOTENCY_WINDOW";

  /** Raised for an unusable environment value. */
  public static final class ConfigException extends RuntimeException {
    private static final long serialVersionUID = 1L;

    public ConfigException(String message) {
      super(message);
    }
  }

  /** Reads the real process environment: the single call site of System.getenv in this service. */
  public static Config fromEnvironment() {
    return from(System.getenv());
  }

  public static Config from(Map<String, String> env) {
    String otlp = env.get(ENV_OTLP);
    long drain = intIn(env, ENV_DRAIN, 2000, 0, 60000);
    long shutdown = intIn(env, ENV_SHUTDOWN, 10000, 1000, 120000);
    if (drain >= shutdown) {
      throw new ConfigException(ENV_DRAIN + " must be shorter than " + ENV_SHUTDOWN);
    }
    return new Config(
        env.getOrDefault(ENV_HOST, "127.0.0.1"),
        intIn(env, ENV_PORT, 8080, 0, 65535),
        env.getOrDefault(ENV_REVISION, "dev"),
        otlp == null || otlp.isEmpty() ? null : otlp,
        drain,
        shutdown,
        intIn(env, ENV_WINDOW, LedgerService.DEFAULT_WINDOW, 1, 1_000_000));
  }

  private static int intIn(Map<String, String> env, String key, int fallback, int lo, int hi) {
    String raw = env.get(key);
    if (raw == null) {
      return fallback;
    }
    try {
      int v = Integer.parseInt(raw);
      if (v >= lo && v <= hi) {
        return v;
      }
    } catch (NumberFormatException e) {
      // fall through to the refusal below; the value is not echoed
    }
    throw new ConfigException(key + " must be an integer in [" + lo + ", " + hi + "]");
  }
}
