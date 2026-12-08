package service.shell

import java.io.{ByteArrayOutputStream, IOException, PrintStream}
import java.net.URI
import java.net.http.{HttpClient, HttpRequest, HttpResponse}
import java.time.Duration
import java.util.concurrent.{CompletableFuture, CountDownLatch, TimeUnit}
import service.core.Event
import service.orchestration.{EventStore, LedgerService}

class ShutdownSuite extends munit.FunSuite:
  private def get(c: HttpClient, port: Int, path: String): HttpResponse[String] =
    c.send(
      HttpRequest.newBuilder(URI.create(s"http://127.0.0.1:$port$path")).timeout(Duration.ofSeconds(5)).nn.build(),
      HttpResponse.BodyHandlers.ofString()
    ).nn

  test("a request in flight across shutdown completes, readiness drops first and new connections are refused"):
    val cfg =
      Config.from(Map("SVC_PORT" -> "0", "SVC_DRAIN_MILLIS" -> "1500", "SVC_SHUTDOWN_MILLIS" -> "8000")).toOption.get
    val logs = Logs(PrintStream(ByteArrayOutputStream()))
    val inStore = CountDownLatch(1)
    val release = CountDownLatch(1)
    val store = new EventStore:
      def append(event: Event): Unit =
        inStore.countDown()
        release.await(10, TimeUnit.SECONDS)
        ()
      def events: Vector[Event] = Vector.empty
    val obs = Observability(Metrics(cfg.revision), SpanSink.Discard)
    val ledger = LedgerService(store, obs)
    assert(ledger.recover(Vector.empty).isRight)
    val api = HttpApi(cfg, ledger, obs, logs)
    api.start()
    val running = Running(api, cfg.drainMillis, cfg.shutdownMillis)
    val port = running.port()
    val client = HttpClient.newHttpClient().nn
    val inFlight = CompletableFuture.supplyAsync: () =>
      try
        client
          .send(
            HttpRequest
              .newBuilder(URI.create(s"http://127.0.0.1:$port/deposit?id=slow&amount=3"))
              .POST(HttpRequest.BodyPublishers.noBody())
              .timeout(Duration.ofSeconds(20))
              .nn
              .build(),
            HttpResponse.BodyHandlers.ofString()
          )
      catch case e: (IOException | InterruptedException) => throw IllegalStateException(e)
    assert(inStore.await(5, TimeUnit.SECONDS), "the request must be inside the handler")
    val closing = CompletableFuture.runAsync(() => running.close())
    var ready = 200
    var i = 0
    while i < 40 && ready == 200 do
      ready = get(client, port, "/readyz").statusCode()
      if ready == 200 then Thread.sleep(50)
      i += 1
    assertEquals(ready, 503, "readiness must drop first, while the listener still answers")
    assert(!inFlight.isDone, "the held request must still be in flight")
    release.countDown()
    val done = inFlight.get(15, TimeUnit.SECONDS)
    assertEquals(done.statusCode(), 200)
    assertEquals(done.body(), "applied\n")
    closing.get(15, TimeUnit.SECONDS)
    assertEquals(ledger.balance, 3L)
    intercept[IOException](get(HttpClient.newHttpClient().nn, port, "/healthz"))
