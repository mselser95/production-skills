package service.shell;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import service.orchestration.LedgerService;

class ShutdownTest {
  private static HttpResponse<String> get(HttpClient c, int port, String path) throws Exception {
    return c.send(
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
            .timeout(Duration.ofSeconds(5))
            .build(),
        HttpResponse.BodyHandlers.ofString());
  }

  @Test
  void aRequestInFlightAcrossShutdownCompletesReadinessDropsFirstAndNewConnectionsAreRefused()
      throws Exception {
    Config cfg =
        Config.from(
            Map.of("SVC_PORT", "0", "SVC_DRAIN_MILLIS", "1500", "SVC_SHUTDOWN_MILLIS", "8000"));
    Logs logs = new Logs(new PrintStream(new ByteArrayOutputStream()));
    CountDownLatch inStore = new CountDownLatch(1);
    CountDownLatch release = new CountDownLatch(1);
    Observability obs = Observability.create(cfg);
    LedgerService ledger =
        new LedgerService(
            e -> {
              inStore.countDown();
              try {
                release.await(10, TimeUnit.SECONDS);
              } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
              }
            },
            obs);
    ledger.recover(java.util.List.of());
    HttpApi api = new HttpApi(cfg, ledger, obs, logs);
    api.start();
    Main.Running running = new Main.Running(api, obs, cfg.drainMillis(), cfg.shutdownMillis());
    int port = running.port();
    HttpClient client = HttpClient.newHttpClient();

    CompletableFuture<HttpResponse<String>> inFlight =
        CompletableFuture.supplyAsync(() -> {
          try {
            return client.send(
                HttpRequest.newBuilder(
                        URI.create("http://127.0.0.1:" + port + "/deposit?id=slow&amount=3"))
                    .POST(HttpRequest.BodyPublishers.noBody())
                    .timeout(Duration.ofSeconds(20))
                    .build(),
                HttpResponse.BodyHandlers.ofString());
          } catch (IOException | InterruptedException e) {
            throw new IllegalStateException(e);
          }
        });
    assertTrue(inStore.await(5, TimeUnit.SECONDS), "the request must be inside the handler");

    CompletableFuture<Void> closing = CompletableFuture.runAsync(running::close);
    int ready = 200;
    for (int i = 0; i < 40 && ready == 200; i++) {
      ready = get(client, port, "/readyz").statusCode();
      if (ready == 200) {
        Thread.sleep(50);
      }
    }
    assertEquals(503, ready, "readiness must drop first, while the listener still answers");
    assertFalse(inFlight.isDone(), "the held request must still be in flight");

    release.countDown();
    HttpResponse<String> done = inFlight.get(15, TimeUnit.SECONDS);
    assertEquals(200, done.statusCode());
    assertEquals("applied\n", done.body());
    closing.get(15, TimeUnit.SECONDS);
    assertEquals(3, ledger.balance());
    assertThrows(IOException.class, () -> get(HttpClient.newHttpClient(), port, "/healthz"));
  }
}
