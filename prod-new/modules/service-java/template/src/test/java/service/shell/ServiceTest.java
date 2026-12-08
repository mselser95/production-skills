package service.shell;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import org.junit.jupiter.api.Test;
import service.orchestration.LedgerService;

class ServiceTest {
  private static HttpResponse<String> call(int port, String method, String path, String... headers)
      throws Exception {
    HttpRequest.Builder b =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
            .method(method, HttpRequest.BodyPublishers.noBody());
    if (headers.length > 0) {
      b.headers(headers);
    }
    return HttpClient.newHttpClient().send(b.build(), HttpResponse.BodyHandlers.ofString());
  }

  @Test
  void servesHealthReadinessWritesMetricsAndDrains() throws Exception {
    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    Config cfg =
        Config.from(Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "0", "SVC_REVISION", "t1"));
    Main.Running r = Main.build(cfg, new Logs(new PrintStream(buf, true, StandardCharsets.UTF_8)));
    int p = r.port();
    assertEquals(200, call(p, "GET", "/healthz").statusCode());
    assertEquals(200, call(p, "GET", "/readyz").statusCode());
    assertEquals(200, call(p, "POST", "/deposit?id=a&amount=5").statusCode());
    assertEquals(200, call(p, "POST", "/deposit?id=a&amount=5").statusCode());
    assertEquals(409, call(p, "POST", "/withdraw?id=b&amount=6").statusCode());
    assertEquals(400, call(p, "POST", "/deposit?id=c&amount=x").statusCode());
    assertEquals(405, call(p, "GET", "/deposit?id=d&amount=1").statusCode());
    assertEquals(404, call(p, "GET", "/nope").statusCode());
    assertEquals("5\n", call(p, "GET", "/balance").body());
    String metrics = call(p, "GET", "/metrics").body();
    assertTrue(metrics.contains("svc_build_info{revision=\"t1\"} 1"), metrics);
    assertTrue(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 1.0"));
    assertTrue(
        metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"duplicate\"} 1.0"));
    assertTrue(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"failed\"} 0.0"));
    assertTrue(metrics.contains("svc_ledger_balance_minor 5.0"));
    r.close();
    r.close();
    assertTrue(buf.toString(StandardCharsets.UTF_8).contains("\"msg\":\"started\""));
  }

  @Test
  void readinessFlipsToUnavailableWhileDraining() throws Exception {
    Config cfg = Config.from(Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "0"));
    Main.Running r = Main.build(cfg, new Logs(new PrintStream(new ByteArrayOutputStream())));
    int p = r.port();
    r.drainStartForTest();
    assertEquals(503, call(p, "GET", "/readyz").statusCode());
    assertEquals(200, call(p, "GET", "/healthz").statusCode());
    r.close();
  }

  @Test
  void readinessReportsRecoveringRecoveredAndFailedRecovery() throws Exception {
    Config cfg = Config.from(Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "0"));
    Logs logs = new Logs(new PrintStream(new ByteArrayOutputStream()));
    Observability obs = Observability.create(cfg);
    LedgerService ledger = new LedgerService(e -> {}, obs, 4);
    HttpApi api = new HttpApi(cfg, ledger, obs, logs);
    api.start();
    int p = api.port();
    assertEquals(503, call(p, "GET", "/readyz").statusCode());
    assertEquals("recovering\n", call(p, "GET", "/readyz").body());
    ledger.recover(java.util.List.of());
    assertEquals(200, call(p, "GET", "/readyz").statusCode());
    // an embedder's second recover is refused and takes nothing down
    try {
      ledger.recover(java.util.List.of());
    } catch (IllegalStateException expected) {
      // refused
    }
    assertEquals(200, call(p, "GET", "/readyz").statusCode());
    api.stop(1);

    LedgerService bad = new LedgerService(e -> {}, obs, 4);
    HttpApi api2 = new HttpApi(cfg, bad, obs, logs);
    api2.start();
    int p2 = api2.port();
    try {
      bad.recover(
          java.util.List.of(new service.core.Event("a", service.core.Event.Kind.WITHDRAW, 1)));
    } catch (IllegalStateException expected) {
      // the journal is corrupt: the service must say so on readiness
    }
    assertEquals(503, call(p2, "GET", "/readyz").statusCode());
    assertEquals("recovery failed\n", call(p2, "GET", "/readyz").body());
    assertEquals(200, call(p2, "GET", "/healthz").statusCode());
    api2.stop(1);
    obs.close();
  }

  @Test
  void aCommandBeforeRecoveryGets503AndChangesNothingThenAppliesOnce() throws Exception {
    Config cfg = Config.from(Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "0"));
    Logs logs = new Logs(new PrintStream(new ByteArrayOutputStream()));
    Observability obs = Observability.create(cfg);
    LedgerService ledger = new LedgerService(e -> {}, obs, 4);
    HttpApi api = new HttpApi(cfg, ledger, obs, logs);
    api.start();
    int p = api.port();
    assertEquals(503, call(p, "POST", "/deposit?id=a&amount=5").statusCode());
    assertEquals("unavailable\n", call(p, "POST", "/deposit?id=a&amount=5").body());
    assertEquals(503, call(p, "GET", "/balance").statusCode());
    assertEquals(200, call(p, "GET", "/healthz").statusCode());
    ledger.recover(java.util.List.of());
    assertEquals("0\n", call(p, "GET", "/balance").body());
    assertEquals(200, call(p, "POST", "/deposit?id=a&amount=5").statusCode());
    assertEquals("duplicate\n", call(p, "POST", "/deposit?id=a&amount=5").body());
    assertEquals("5\n", call(p, "GET", "/balance").body());
    api.stop(1);
    obs.close();
  }

  @Test
  void anIncomingTraceparentIsContinuedAndReturned() throws Exception {
    Config cfg = Config.from(Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "0"));
    Main.Running r = Main.build(cfg, new Logs(new PrintStream(new ByteArrayOutputStream())));
    String trace = "0af7651916cd43dd8448eb211c80319c";
    HttpResponse<String> resp =
        call(r.port(), "GET", "/healthz", "traceparent", "00-" + trace + "-b7ad6b7169203331-01");
    String tp = resp.headers().firstValue("traceparent").orElse("");
    assertTrue(tp.startsWith("00-" + trace + "-"), tp);
    r.close();
  }

  @Test
  void logsEscapeQuotesAndControlCharacters() {
    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    new Logs(new PrintStream(buf, true, StandardCharsets.UTF_8)).info("a\"b\n", Map.of("k", "\\"));
    String line = buf.toString(StandardCharsets.UTF_8);
    assertTrue(line.contains("\"msg\":\"a\\\"b\\u000a\""), line);
    assertTrue(line.contains("\"k\":\"\\\\\""), line);
  }
}
