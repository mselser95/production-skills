package service.shell

/** Raised for an unusable environment value. */
class ConfigException(
    message: String,
) : RuntimeException(message)

/**
 * The ONLY place the process environment is read. A bad value names the variable and never echoes
 * the rejected value.
 */
data class Config(
    val host: String,
    val port: Int,
    val revision: String,
    val otlpEndpoint: String?,
    val drainMillis: Long,
    val shutdownMillis: Long,
    val idempotencyWindow: Int,
) {
    companion object {
        const val ENV_HOST: String = "SVC_HOST"
        const val ENV_PORT: String = "SVC_PORT"
        const val ENV_REVISION: String = "SVC_REVISION"
        const val ENV_OTLP: String = "OTEL_EXPORTER_OTLP_ENDPOINT"
        const val ENV_DRAIN: String = "SVC_DRAIN_MILLIS"
        const val ENV_SHUTDOWN: String = "SVC_SHUTDOWN_MILLIS"
        const val ENV_WINDOW: String = "SVC_IDEMPOTENCY_WINDOW"

        /** Reads the real process environment: the single call site of System.getenv in this service. */
        fun fromEnvironment(): Config = from(System.getenv())

        fun from(env: Map<String, String>): Config {
            val drain = intIn(env, ENV_DRAIN, 2000, 0, 60000).toLong()
            val shutdown = intIn(env, ENV_SHUTDOWN, 10000, 1000, 120000).toLong()
            if (drain >= shutdown) {
                throw ConfigException("$ENV_DRAIN must be shorter than $ENV_SHUTDOWN")
            }
            return Config(
                host = env[ENV_HOST] ?: "127.0.0.1",
                port = intIn(env, ENV_PORT, 8080, 0, 65535),
                revision = env[ENV_REVISION] ?: "dev",
                otlpEndpoint = env[ENV_OTLP]?.takeIf { it.isNotEmpty() },
                drainMillis = drain,
                shutdownMillis = shutdown,
                idempotencyWindow = intIn(env, ENV_WINDOW, 100_000, 1, 10_000_000),
            )
        }

        private fun intIn(
            env: Map<String, String>,
            key: String,
            fallback: Int,
            lo: Int,
            hi: Int,
        ): Int {
            val raw = env[key] ?: return fallback
            val v = raw.toIntOrNull()
            if (v != null && v in lo..hi) {
                return v
            }
            // the value is not echoed
            throw ConfigException("$key must be an integer in [$lo, $hi]")
        }
    }
}
