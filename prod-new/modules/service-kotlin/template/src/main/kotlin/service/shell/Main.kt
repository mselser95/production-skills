package service.shell

import service.orchestration.LedgerService

/** Composition root: builds the service from a Config. */
fun build(
    config: Config,
    logs: Logs,
): Running {
    val obs = Observability.create(config)
    val store = MemoryStore()
    val ledger = LedgerService(store, obs, config.idempotencyWindow)
    val api = HttpApi(config, ledger, obs, logs)
    api.start()
    // readiness is false until this succeeds; a durable store makes it a real replay. A corrupt journal leaves the process
    // alive but unready, refusing every command (the message names the entry's index and id, never an amount).
    try {
        ledger.recover(store.entries())
    } catch (e: IllegalStateException) {
        logs.error("recovery failed", mapOf("error" to e.message.orEmpty()))
    }
    logs.info("started", mapOf("port" to api.port().toString(), "revision" to config.revision))
    return Running(api, obs, config.drainMillis, config.shutdownMillis)
}

/** Entry point: wires graceful shutdown on SIGTERM. */
fun main() {
    val logs = Logs(System.out)
    val running = build(Config.fromEnvironment(), logs)
    Runtime.getRuntime().addShutdownHook(
        Thread.ofPlatform().name("shutdown").unstarted {
            logs.info("stopping", emptyMap())
            try {
                running.close()
            } catch (e: RuntimeException) {
                logs.error("shutdown failed", mapOf("error" to e.javaClass.simpleName))
                Runtime.getRuntime().halt(1)
            }
            logs.info("stopped", emptyMap())
            // A completed drain is a success. After SIGTERM the JVM would exit 143 (128+15), which an
            // orchestrator reads as a crash; halt(0) skips only the remaining hooks (there are none).
            Runtime.getRuntime().halt(0)
        },
    )
}
