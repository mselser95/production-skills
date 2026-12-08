package service.shell

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import io.opentelemetry.api.trace.SpanKind
import io.opentelemetry.context.Context
import io.opentelemetry.context.propagation.TextMapGetter
import io.opentelemetry.context.propagation.TextMapSetter
import service.core.Event
import service.core.Kind
import service.core.Outcome
import service.orchestration.LedgerService
import service.orchestration.NotServingException
import java.net.InetSocketAddress
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The HTTP surface on the JDK's built-in server, one virtual thread per request. Routes: GET
 * /healthz (liveness), GET /readyz (readiness, 503 until recovery has succeeded and while draining), GET /metrics (Prometheus text),
 * GET /balance, POST /deposit and /withdraw with query parameters id and amount. An incoming W3C
 * traceparent becomes the parent of the request span and the response carries the span's own
 * traceparent. Every value that comes from the JDK server is wrapped at this edge: a platform type
 * never travels further than the line that received it.
 */
class HttpApi(
    config: Config,
    private val ledger: LedgerService,
    private val obs: Observability,
    private val logs: Logs,
) {
    private val server: HttpServer = HttpServer.create(InetSocketAddress(config.host, config.port), 0)
    private val ready = AtomicBoolean(true)

    init {
        server.executor = Executors.newVirtualThreadPerTaskExecutor()
        server.createContext("/") { handle(it) }
        obs.bindReadiness(
            { ledger.recovered() && !ledger.recoveryFailed() && ready.get() },
            { ledger.recoveryFailed() },
        )
    }

    fun start() = server.start()

    fun port(): Int = server.address.port

    /** Flips readiness first so a load balancer stops sending before the listener closes. */
    fun drainStart() = ready.set(false)

    fun stop(graceSeconds: Int) = server.stop(graceSeconds)

    private fun handle(ex: HttpExchange) {
        val propagator = obs.openTelemetry().propagators.textMapPropagator
        val parent = propagator.extract(Context.current(), ex, GET)
        val path: String = ex.requestURI.path.orEmpty()
        val method: String = ex.requestMethod.orEmpty()
        val span =
            obs
                .tracer()
                .spanBuilder("http $method ${routeName(path)}")
                .setParent(parent)
                .setSpanKind(SpanKind.SERVER)
                .startSpan()
        try {
            span.makeCurrent().use {
                propagator.inject(Context.current(), ex, SET)
                route(ex, method, path)
            }
        } catch (e: NotServingException) {
            // same class as readiness: the service is up and will not serve until recovery has succeeded; no detail leaves the process
            reply(ex, 503, "unavailable\n")
        } catch (e: RuntimeException) {
            logs.error("request failed", mapOf("path" to path, "error" to e.javaClass.simpleName))
            reply(ex, 500, "internal error\n")
        } finally {
            span.end()
            ex.close()
        }
    }

    private fun route(
        ex: HttpExchange,
        method: String,
        path: String,
    ) {
        when (path) {
            "/healthz" -> {
                reply(ex, 200, "ok\n")
            }

            "/readyz" -> {
                if (ledger.recoveryFailed()) {
                    reply(ex, 503, "recovery failed\n")
                } else if (!ledger.recovered()) {
                    reply(ex, 503, "recovering\n")
                } else if (ready.get()) {
                    reply(ex, 200, "ready\n")
                } else {
                    reply(ex, 503, "draining\n")
                }
            }

            "/metrics" -> {
                reply(ex, 200, obs.scrape())
            }

            "/balance" -> {
                reply(ex, 200, "${ledger.balance()}\n")
            }

            "/deposit", "/withdraw" -> {
                if (method == "POST") {
                    write(ex, if (path == "/deposit") Kind.DEPOSIT else Kind.WITHDRAW)
                } else {
                    reply(ex, 405, "method not allowed\n")
                }
            }

            else -> {
                reply(ex, 404, "not found\n")
            }
        }
    }

    private fun write(
        ex: HttpExchange,
        kind: Kind,
    ) {
        val q = parse(ex.requestURI.rawQuery.orEmpty())
        val amount = (q["amount"] ?: "").toLongOrNull() ?: -1L
        val outcome = ledger.apply(Event(q["id"] ?: "", kind, amount))
        val status =
            when (outcome) {
                Outcome.APPLIED, Outcome.DUPLICATE -> 200
                Outcome.REJECTED -> 409
                Outcome.INVALID -> 400
            }
        reply(ex, status, outcome.name.lowercase(Locale.ROOT) + "\n")
    }

    private fun reply(
        ex: HttpExchange,
        status: Int,
        body: String,
    ) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        ex.responseHeaders.set("Content-Type", "text/plain; charset=utf-8")
        ex.sendResponseHeaders(status, bytes.size.toLong())
        ex.responseBody.use { it.write(bytes) }
    }

    companion object {
        private const val MAX_QUERY = 512
        private val ROUTES = setOf("/healthz", "/readyz", "/metrics", "/balance", "/deposit", "/withdraw")

        private val GET =
            object : TextMapGetter<HttpExchange> {
                @Deprecated("TextMapGetter still declares it; the propagators read through get()")
                override fun keys(carrier: HttpExchange): Iterable<String> = carrier.requestHeaders.keys

                override fun get(
                    carrier: HttpExchange?,
                    key: String,
                ): String? = carrier?.requestHeaders?.getFirst(key)
            }
        private val SET =
            TextMapSetter<HttpExchange> { carrier, key, value ->
                carrier?.responseHeaders?.set(key, value)
            }

        private fun routeName(path: String): String = if (path in ROUTES) path else "other"

        internal fun parse(query: String): Map<String, String> {
            val out = HashMap<String, String>()
            if (query.length > MAX_QUERY) {
                return out
            }
            for (pair in query.split("&")) {
                val eq = pair.indexOf('=')
                if (eq > 0) {
                    out.putIfAbsent(pair.substring(0, eq), pair.substring(eq + 1))
                }
            }
            return out
        }
    }
}
