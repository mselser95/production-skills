package service.shell;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.context.Context;
import io.opentelemetry.context.Scope;
import io.opentelemetry.context.propagation.TextMapGetter;
import io.opentelemetry.context.propagation.TextMapSetter;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import org.jspecify.annotations.Nullable;
import service.core.Event;
import service.core.Outcome;
import service.orchestration.LedgerService;
import service.orchestration.NotServingException;

/**
 * The HTTP surface on the JDK's built-in server, one virtual thread per request. Routes: GET
 * /healthz (liveness), GET /readyz (readiness, 503 while draining, before recovery and after a
 * failed one), GET /metrics (Prometheus text), GET /balance, POST /deposit and /withdraw with query
 * parameters id and amount. An incoming W3C traceparent becomes the parent of the request span and
 * the response carries the span's own traceparent.
 */
public final class HttpApi {
  private static final int MAX_QUERY = 512;
  private static final TextMapGetter<HttpExchange> GET =
      new TextMapGetter<>() {
        @Override
        @SuppressWarnings("deprecation")
        public Iterable<String> keys(HttpExchange e) {
          return e.getRequestHeaders().keySet();
        }

        @Override
        public @Nullable String get(@Nullable HttpExchange e, String key) {
          return e == null ? null : e.getRequestHeaders().getFirst(key);
        }
      };
  private static final TextMapSetter<HttpExchange> SET =
      (e, key, value) -> {
        if (e != null) {
          e.getResponseHeaders().set(key, value);
        }
      };

  private final HttpServer server;
  private final AtomicBoolean ready = new AtomicBoolean(true);
  private final LedgerService ledger;
  private final Observability obs;
  private final Logs logs;

  public HttpApi(Config config, LedgerService ledger, Observability obs, Logs logs)
      throws IOException {
    this.ledger = ledger;
    this.obs = obs;
    this.logs = logs;
    this.server = HttpServer.create(new InetSocketAddress(config.host(), config.port()), 0);
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.createContext("/", this::handle);
  }

  public void start() {
    server.start();
  }

  public int port() {
    return server.getAddress().getPort();
  }

  /** Flips readiness first so a load balancer stops sending before the listener closes. */
  public void drainStart() {
    ready.set(false);
  }

  public void stop(int graceSeconds) {
    server.stop(graceSeconds);
  }

  private void handle(HttpExchange ex) throws IOException {
    Context parent =
        obs.openTelemetry()
            .getPropagators()
            .getTextMapPropagator()
            .extract(Context.current(), ex, GET);
    String path = ex.getRequestURI().getPath();
    Span span =
        obs.tracer()
            .spanBuilder("http " + ex.getRequestMethod() + " " + route(path))
            .setParent(parent)
            .setSpanKind(SpanKind.SERVER)
            .startSpan();
    try (Scope ignored = span.makeCurrent()) {
      obs.openTelemetry()
          .getPropagators()
          .getTextMapPropagator()
          .inject(Context.current(), ex, SET);
      route(ex, path);
    } catch (NotServingException e) {
      // the same class as readiness: up, and not serving until recovery has succeeded; no detail
      // leaves the process
      reply(ex, 503, "unavailable\n");
    } catch (RuntimeException e) {
      logs.error("request failed", Map.of("path", path, "error", e.getClass().getSimpleName()));
      reply(ex, 500, "internal error\n");
    } finally {
      span.end();
      ex.close();
    }
  }

  private static String route(String path) {
    return switch (path) {
      case "/healthz", "/readyz", "/metrics", "/balance", "/deposit", "/withdraw" -> path;
      default -> "other";
    };
  }

  private void route(HttpExchange ex, String path) throws IOException {
    String method = ex.getRequestMethod();
    switch (path) {
      case "/healthz" -> reply(ex, 200, "ok\n");
      case "/readyz" -> {
        boolean ok = ready.get() && ledger.recovered();
        String body =
            !ready.get() ? "draining" : ledger.recovered() ? "ready" : ledger.notReadyReason();
        reply(ex, ok ? 200 : 503, body + "\n");
      }
      case "/metrics" -> reply(ex, 200, obs.scrape());
      case "/balance" -> reply(ex, 200, ledger.balance() + "\n");
      case "/deposit", "/withdraw" -> {
        if (!method.equals("POST")) {
          reply(ex, 405, "method not allowed\n");
          return;
        }
        write(ex, path.equals("/deposit") ? Event.Kind.DEPOSIT : Event.Kind.WITHDRAW);
      }
      default -> reply(ex, 404, "not found\n");
    }
  }

  private void write(HttpExchange ex, Event.Kind kind) throws IOException {
    String query = ex.getRequestURI().getRawQuery();
    Map<String, String> q = parse(query == null ? "" : query);
    long amount;
    try {
      amount = Long.parseLong(q.getOrDefault("amount", ""));
    } catch (NumberFormatException e) {
      amount = -1;
    }
    Outcome outcome = ledger.apply(new Event(q.getOrDefault("id", ""), kind, amount));
    int status =
        switch (outcome) {
          case APPLIED, DUPLICATE -> 200;
          case REJECTED -> 409;
          case INVALID -> 400;
        };
    reply(ex, status, outcome.name().toLowerCase(java.util.Locale.ROOT) + "\n");
  }

  static Map<String, String> parse(String query) {
    Map<String, String> out = new HashMap<>();
    if (query.length() > MAX_QUERY) {
      return out;
    }
    for (String pair : query.split("&", -1)) {
      int eq = pair.indexOf('=');
      if (eq > 0) {
        out.putIfAbsent(pair.substring(0, eq), pair.substring(eq + 1));
      }
    }
    return out;
  }

  private static void reply(HttpExchange ex, int status, String body) throws IOException {
    byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
    ex.getResponseHeaders().set("Content-Type", "text/plain; charset=utf-8");
    ex.sendResponseHeaders(status, bytes.length);
    try (OutputStream os = ex.getResponseBody()) {
      os.write(bytes);
    }
  }
}
