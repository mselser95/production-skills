package service.shell;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.prometheusmetrics.PrometheusConfig;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator;
import io.opentelemetry.context.Scope;
import io.opentelemetry.context.propagation.ContextPropagators;
import io.opentelemetry.exporter.otlp.trace.OtlpGrpcSpanExporter;
import io.opentelemetry.sdk.OpenTelemetrySdk;
import io.opentelemetry.sdk.trace.SdkTracerProvider;
import io.opentelemetry.sdk.trace.SdkTracerProviderBuilder;
import io.opentelemetry.sdk.trace.export.BatchSpanProcessor;
import io.prometheus.metrics.core.metrics.Info;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Supplier;
import service.core.Outcome;
import service.orchestration.Telemetry;

/**
 * Binds the Telemetry port: OpenTelemetry SDK for traces (W3C trace context in and out) and
 * Micrometer for metrics (Prometheus text on /metrics). Span names and metric series are the ones
 * declared in observability/.
 */
public final class Observability implements Telemetry, AutoCloseable {
  private final PrometheusMeterRegistry registry =
      new PrometheusMeterRegistry(PrometheusConfig.DEFAULT);
  private final OpenTelemetrySdk otel;
  private final Tracer tracer;
  private static final String FAILED = "failed";
  private final AtomicLong balance = new AtomicLong();

  public Observability(Config config, OpenTelemetrySdk custom) {
    this.otel = custom;
    this.tracer = custom.getTracer("service");
    register(config.revision());
  }

  /** Production wiring: an OTLP exporter only when an endpoint is configured. */
  public static Observability create(Config config) {
    SdkTracerProviderBuilder provider = SdkTracerProvider.builder();
    String endpoint = config.otlpEndpoint();
    if (endpoint != null) {
      provider.addSpanProcessor(
          BatchSpanProcessor.builder(OtlpGrpcSpanExporter.builder().setEndpoint(endpoint).build())
              .build());
    }
    OpenTelemetrySdk sdk =
        OpenTelemetrySdk.builder()
            .setTracerProvider(provider.build())
            .setPropagators(ContextPropagators.create(W3CTraceContextPropagator.getInstance()))
            .build();
    return new Observability(config, sdk);
  }

  private void register(String revision) {
    Info info =
        Info.builder()
            .name("svc_build")
            .help("Build info: the value is always 1 and the revision is the label.")
            .labelNames("revision")
            .build();
    info.setLabelValues(revision);
    registry.getPrometheusRegistry().register(info);
    Gauge.builder("svc_ledger_balance_minor", balance, AtomicLong::doubleValue).register(registry);
    for (String command : new String[] {"deposit", "withdraw"}) {
      for (Outcome o : Outcome.values()) {
        Counter.builder("svc_commands")
            .tag("command", command)
            .tag("outcome", name(o))
            .register(registry);
      }
      Counter.builder("svc_commands")
          .tag("command", command)
          .tag("outcome", FAILED)
          .register(registry);
    }
  }

  private static String name(Outcome o) {
    return o.name().toLowerCase(java.util.Locale.ROOT);
  }

  public OpenTelemetry openTelemetry() {
    return otel;
  }

  public Tracer tracer() {
    return tracer;
  }

  public String scrape() {
    return registry.scrape();
  }

  @Override
  public <T> T span(String name, Supplier<T> body) {
    Span span = tracer.spanBuilder(name).startSpan();
    try (Scope ignored = span.makeCurrent()) {
      return body.get();
    } catch (RuntimeException e) {
      span.setStatus(StatusCode.ERROR);
      throw e;
    } finally {
      span.end();
    }
  }

  @Override
  public void command(String command, Outcome outcome) {
    registry.counter("svc_commands", "command", command, "outcome", name(outcome)).increment();
  }

  @Override
  public void commandFailed(String command) {
    registry.counter("svc_commands", "command", command, "outcome", FAILED).increment();
  }

  @Override
  public void balance(long minorUnits) {
    balance.set(minorUnits);
  }

  @Override
  public void close() {
    otel.getSdkTracerProvider().close();
    registry.close();
  }
}
