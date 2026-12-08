package service.shell

/** A bad environment value: names the variable, never echoes the rejected value. */
final case class ConfigError(variable: String, message: String)

/** The service configuration. */
final case class Config(
    host: String,
    port: Int,
    revision: String,
    drainMillis: Long,
    shutdownMillis: Long,
    idempotencyWindow: Int
)

/** The ONLY place the process environment is read. A bad value names the variable and never echoes it. */
object Config:
  val EnvHost = "SVC_HOST"
  val EnvPort = "SVC_PORT"
  val EnvRevision = "SVC_REVISION"
  val EnvDrain = "SVC_DRAIN_MILLIS"
  val EnvShutdown = "SVC_SHUTDOWN_MILLIS"
  val EnvWindow = "SVC_IDEMPOTENCY_WINDOW"

  /** Reads the real process environment: the single call site of sys.env in this service. */
  def fromEnvironment(): Either[ConfigError, Config] = from(sys.env)

  def from(env: Map[String, String]): Either[ConfigError, Config] =
    for
      drain <- intIn(env, EnvDrain, 2000, 0, 60000)
      shutdown <- intIn(env, EnvShutdown, 10000, 1000, 120000)
      _ <- Either.cond(drain < shutdown, (), ConfigError(EnvDrain, s"$EnvDrain must be shorter than $EnvShutdown"))
      port <- intIn(env, EnvPort, 8080, 0, 65535)
      window <- intIn(env, EnvWindow, 100_000, 1, 1_000_000)
    yield Config(
      host = env.getOrElse(EnvHost, "127.0.0.1"),
      port = port,
      revision = env.getOrElse(EnvRevision, "dev"),
      drainMillis = drain.toLong,
      shutdownMillis = shutdown.toLong,
      idempotencyWindow = window
    )

  private def intIn(env: Map[String, String], key: String, fallback: Int, lo: Int, hi: Int): Either[ConfigError, Int] =
    env.get(key) match
      case None      => Right(fallback)
      case Some(raw) =>
        // the rejected value is not echoed
        raw.toIntOption
          .filter(v => v >= lo && v <= hi)
          .toRight(ConfigError(key, s"$key must be an integer in [$lo, $hi]"))
