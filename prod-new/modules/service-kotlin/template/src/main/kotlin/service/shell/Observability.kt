package service.shell

import io.micrometer.core.instrument.Counter
import io.micrometer.core.instrument.Gauge
import io.micrometer.prometheusmetrics.PrometheusConfig
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry
import io.opentelemetry.api.OpenTelemetry
import io.opentelemetry.api.trace.StatusCode
import io.opentelemetry.api.trace.Tracer
import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator
import io.opentelemetry.context.propagation.ContextPropagators
import io.opentelemetry.exporter.otlp.trace.OtlpGrpcSpanExporter
import io.opentelemetry.sdk.OpenTelemetrySdk
import io.opentelemetry.sdk.trace.SdkTracerProvider
import io.opentelemetry.sdk.trace.export.BatchSpanProcessor
import io.prometheus.metrics.core.metrics.Info
import service.core.Outcome
import service.orchestration.Telemetry
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

/**
 * Binds the Telemetry port: OpenTelemetry SDK for traces (W3C trace context in and out) and
 * Micrometer for metrics (Prometheus text on /metrics). Span names and metric series are the ones
 * declared in observability/.
 */
class Observability(
    config: Config,
    private val otel: OpenTelemetrySdk,
) : Telemetry,
    AutoCloseable {
    private val registry = PrometheusMeterRegistry(PrometheusConfig.DEFAULT)
    private val tracer: Tracer = otel.getTracer("service")
    private val balance = AtomicLong()

    init {
        register(config.revision)
    }

    private fun register(revision: String) {
        val info =
            Info
                .builder()
                .name("svc_build")
                .help("Build info: the value is always 1 and the revision is the label.")
                .labelNames("revision")
                .build()
        info.setLabelValues(revision)
        registry.prometheusRegistry.register(info)
        Gauge.builder("svc_ledger_balance_minor", balance) { it.toDouble() }.register(registry)
        for (command in listOf("deposit", "withdraw")) {
            for (o in Outcome.entries) {
                Counter
                    .builder("svc_commands")
                    .tag("command", command)
                    .tag("outcome", name(o))
                    .register(registry)
            }
            Counter
                .builder("svc_commands")
                .tag("command", command)
                .tag("outcome", FAILED)
                .register(registry)
        }
    }

    fun openTelemetry(): OpenTelemetry = otel

    fun tracer(): Tracer = tracer

    fun scrape(): String = registry.scrape()

    override fun <T> span(
        name: String,
        body: () -> T,
    ): T {
        val span = tracer.spanBuilder(name).startSpan()
        try {
            span.makeCurrent().use { return body() }
        } catch (e: RuntimeException) {
            span.setStatus(StatusCode.ERROR)
            throw e
        } finally {
            span.end()
        }
    }

    override fun command(
        command: String,
        outcome: Outcome,
    ) {
        registry.counter("svc_commands", "command", command, "outcome", name(outcome)).increment()
    }

    override fun commandFailed(command: String) {
        registry.counter("svc_commands", "command", command, "outcome", FAILED).increment()
    }

    override fun balance(minorUnits: Long) {
        balance.set(minorUnits)
    }

    override fun close() {
        otel.sdkTracerProvider.close()
        registry.close()
    }

    companion object {
        /** Production wiring: an OTLP exporter only when an endpoint is configured. */
        fun create(config: Config): Observability {
            val provider = SdkTracerProvider.builder()
            val endpoint = config.otlpEndpoint
            if (endpoint != null) {
                provider.addSpanProcessor(
                    BatchSpanProcessor.builder(OtlpGrpcSpanExporter.builder().setEndpoint(endpoint).build()).build(),
                )
            }
            val sdk =
                OpenTelemetrySdk
                    .builder()
                    .setTracerProvider(provider.build())
                    .setPropagators(ContextPropagators.create(W3CTraceContextPropagator.getInstance()))
                    .build()
            return Observability(config, sdk)
        }

        private const val FAILED = "failed"

        private fun name(o: Outcome): String = o.name.lowercase(Locale.ROOT)
    }
}
