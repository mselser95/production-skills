package service.shell

/** A running service; close() drains: readiness off, wait, stop the listener. */
final class Running private[shell] (api: HttpApi, drainMillis: Long, shutdownMillis: Long) extends AutoCloseable:
  private var closed = false

  def port(): Int = api.port()

  private[shell] def drainStartForTest(): Unit = api.drainStart()

  override def close(): Unit = synchronized:
    if !closed then
      closed = true
      api.drainStart()
      try Thread.sleep(drainMillis)
      catch case _: InterruptedException => Thread.currentThread().interrupt()
      api.stop(math.max(1L, (shutdownMillis - drainMillis + 999) / 1000).toInt)
