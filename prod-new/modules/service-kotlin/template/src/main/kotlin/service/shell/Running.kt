package service.shell

/** A running service; close() drains: readiness off, wait, stop the listener, flush telemetry. */
class Running internal constructor(
    private val api: HttpApi,
    private val obs: Observability,
    private val drainMillis: Long,
    private val shutdownMillis: Long,
) : AutoCloseable {
    private var closed = false

    fun port(): Int = api.port()

    internal fun drainStartForTest() = api.drainStart()

    @Synchronized
    override fun close() {
        if (closed) {
            return
        }
        closed = true
        api.drainStart()
        try {
            Thread.sleep(drainMillis)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        api.stop(maxOf(1L, (shutdownMillis - drainMillis + 999) / 1000).toInt())
        obs.close()
    }
}
