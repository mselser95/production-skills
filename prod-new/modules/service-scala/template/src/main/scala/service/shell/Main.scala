package service.shell

import service.orchestration.{EventStore, LedgerService}

object Main:
  /** Composition root: builds the service from a Config over a journal. The writer recovers from the journal first, so
    * a restart over the same journal continues with the same balance and the same idempotency window. A journal the
    * core refuses leaves the service up but not ready: it answers 503 on every route that needs the state.
    */
  def build(config: Config, logs: Logs, store: EventStore = MemoryStore(), sink: SpanSink = SpanSink.Discard): Running =
    val obs = Observability(Metrics(config.revision), sink)
    val ledger = LedgerService(store, obs, config.idempotencyWindow)
    ledger.recover(store.events) match
      case Left(error) => logs.error("recovery failed", Map("error" -> error.message))
      case Right(_)    => ()
    val api = HttpApi(config, ledger, obs, logs)
    api.start()
    logs.info("started", Map("port" -> api.port().toString, "revision" -> config.revision))
    Running(api, config.drainMillis, config.shutdownMillis)

  /** Entry point: wires graceful shutdown on SIGTERM. */
  def main(args: Array[String]): Unit =
    val logs = Logs(System.out)
    Config.fromEnvironment() match
      case Left(error) =>
        logs.error("invalid configuration", Map("variable" -> error.variable, "reason" -> error.message))
        Runtime.getRuntime.halt(2)
      case Right(config) =>
        val running = build(config, logs)
        Runtime.getRuntime.addShutdownHook(
          Thread
            .ofPlatform()
            .name("shutdown")
            .unstarted: () =>
              logs.info("stopping", Map.empty)
              try running.close()
              catch
                case e: RuntimeException =>
                  logs.error("shutdown failed", Map("error" -> e.getClass.getSimpleName.nn))
                  Runtime.getRuntime.halt(1)
              logs.info("stopped", Map.empty)
              // A completed drain is a success. After SIGTERM the JVM would exit 143 (128+15), which an orchestrator
              // reads as a crash; halt(0) skips only the remaining hooks (there are none).
              Runtime.getRuntime.halt(0)
        )
