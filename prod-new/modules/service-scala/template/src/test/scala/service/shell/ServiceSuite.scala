package service.shell

import java.io.{ByteArrayOutputStream, PrintStream}
import java.net.URI
import java.net.http.{HttpClient, HttpRequest, HttpResponse}
import java.nio.charset.StandardCharsets
import service.core.{Event, Kind}
import service.orchestration.EventStore

class ServiceSuite extends munit.FunSuite:
  private val client = HttpClient.newHttpClient().nn

  private def call(port: Int, method: String, path: String, headers: String*): HttpResponse[String] =
    val b = HttpRequest
      .newBuilder(URI.create(s"http://127.0.0.1:$port$path"))
      .method(method, HttpRequest.BodyPublishers.noBody())
      .nn
    if headers.nonEmpty then b.headers(headers*): Unit
    client.send(b.build(), HttpResponse.BodyHandlers.ofString()).nn

  private def quiet(): Logs = Logs(PrintStream(ByteArrayOutputStream()))

  private def cfg(extra: (String, String)*): Config =
    Config.from(Map("SVC_PORT" -> "0", "SVC_DRAIN_MILLIS" -> "0") ++ extra).fold(e => fail(e.variable), identity)

  test("serves health, readiness, writes and metrics, and drains"):
    val buf = ByteArrayOutputStream()
    val r = Main.build(cfg("SVC_REVISION" -> "t1"), Logs(PrintStream(buf, true, StandardCharsets.UTF_8)))
    val p = r.port()
    assertEquals(call(p, "GET", "/healthz").statusCode(), 200)
    assertEquals(call(p, "GET", "/readyz").statusCode(), 200)
    assertEquals(call(p, "POST", "/deposit?id=a&amount=5").statusCode(), 200)
    assertEquals(call(p, "POST", "/deposit?id=a&amount=5").statusCode(), 200)
    assertEquals(call(p, "POST", "/withdraw?id=b&amount=6").statusCode(), 409)
    assertEquals(call(p, "POST", "/deposit?id=c&amount=x").statusCode(), 400)
    assertEquals(call(p, "GET", "/deposit?id=d&amount=1").statusCode(), 405)
    assertEquals(call(p, "GET", "/nope").statusCode(), 404)
    assertEquals(call(p, "GET", "/balance").body(), "5\n")
    val metrics = call(p, "GET", "/metrics").body().nn
    assert(metrics.contains("svc_build_info{revision=\"t1\"} 1"), metrics)
    assert(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 1"))
    assert(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"duplicate\"} 1"))
    assert(metrics.contains("svc_ledger_balance_minor 5"))
    r.close()
    r.close()
    assert(buf.toString(StandardCharsets.UTF_8).contains("\"msg\":\"started\""))

  test("readiness flips to unavailable while draining"):
    val r = Main.build(cfg(), quiet())
    val p = r.port()
    r.drainStartForTest()
    assertEquals(call(p, "GET", "/readyz").statusCode(), 503)
    assert(call(p, "GET", "/metrics").body().nn.contains("\nsvc_ready 0\n"))
    assertEquals(call(p, "GET", "/healthz").statusCode(), 200)
    r.close()

  test("an incoming traceparent is continued and returned"):
    val spans = scala.collection.mutable.ArrayBuffer.empty[FinishedSpan]
    val r = Main.build(cfg(), quiet(), sink = s => synchronized { spans += s; () })
    val trace = "0af7651916cd43dd8448eb211c80319c"
    val resp = call(r.port(), "POST", "/deposit?id=a&amount=1", "traceparent", s"00-$trace-b7ad6b7169203331-01")
    val tp = resp.headers().firstValue("traceparent").orElse("")
    assert(tp.startsWith(s"00-$trace-"), tp)
    r.close()
    val byName = spans.map(s => s.name -> s).toMap
    assertEquals(byName("http POST /deposit").context.parentId, Some("b7ad6b7169203331"))
    assertEquals(byName("svc.deposit").context.traceId, trace)
    assertEquals(byName("svc.deposit").context.parentId, Some(byName("http POST /deposit").context.spanId))

  test("logs escape quotes and control characters"):
    val buf = ByteArrayOutputStream()
    Logs(PrintStream(buf, true, StandardCharsets.UTF_8)).info("a\"b\n", Map("k" -> "\\"))
    val line = buf.toString(StandardCharsets.UTF_8)
    assert(line.contains("\"msg\":\"a\\\"b\\u000a\""), line)
    assert(line.contains("\"k\":\"\\\\\""), line)

  test("a request that fails answers 500 and the ledger is not wiped"):
    var failures = 1
    val store = new EventStore:
      private var log = Vector.empty[Event]
      def append(event: Event): Unit = synchronized:
        if failures > 0 then
          failures -= 1
          throw IllegalStateException("disk")
        log = log :+ event
      def events: Vector[Event] = synchronized(log)
    val r = Main.build(cfg(), quiet(), store)
    val p = r.port()
    assertEquals(call(p, "POST", "/deposit?id=a&amount=5").statusCode(), 500)
    assertEquals(call(p, "GET", "/balance").body(), "0\n")
    assertEquals(call(p, "POST", "/deposit?id=a&amount=5").statusCode(), 200)
    assertEquals(call(p, "POST", "/deposit?id=b&amount=2").statusCode(), 200)
    assertEquals(call(p, "GET", "/balance").body(), "7\n")
    assertEquals(call(p, "GET", "/healthz").statusCode(), 200)
    r.close()

  test("a restarted service over the same journal continues with the same balance"):
    val store = MemoryStore()
    val first = Main.build(cfg(), quiet(), store)
    assertEquals(call(first.port(), "POST", "/deposit?id=a&amount=5").statusCode(), 200)
    assertEquals(call(first.port(), "POST", "/withdraw?id=b&amount=2").statusCode(), 200)
    // the first process is gone (its server is closed); the second starts over the same journal
    first.close()
    val second = Main.build(cfg(), quiet(), store)
    val p = second.port()
    assertEquals(call(p, "GET", "/balance").body(), "3\n")
    // the metrics gauge is rebuilt from the journal too, and a retry of an applied command is a duplicate
    assert(call(p, "GET", "/metrics").body().nn.contains("svc_ledger_balance_minor 3"))
    assertEquals(call(p, "POST", "/deposit?id=a&amount=5").body(), "duplicate\n")
    assertEquals(call(p, "GET", "/balance").body(), "3\n")
    second.close()

  test("a journal the core refuses leaves the service up but not ready, and it serves no state"):
    val store = MemoryStore()
    store.append(Event("a", Kind.Deposit, 5))
    store.append(Event("b", Kind.Withdraw, 9))
    val buf = ByteArrayOutputStream()
    val r = Main.build(cfg(), Logs(PrintStream(buf, true, StandardCharsets.UTF_8)), store)
    val p = r.port()
    assertEquals(call(p, "GET", "/healthz").statusCode(), 200)
    assertEquals(call(p, "GET", "/readyz").statusCode(), 503)
    val failedMetrics = call(p, "GET", "/metrics").body().nn
    assert(
      failedMetrics.contains("\nsvc_ready 0\n") && failedMetrics.contains("\nsvc_recovery_failed 1\n"),
      failedMetrics
    )
    assertEquals(call(p, "GET", "/balance").statusCode(), 503)
    assertEquals(call(p, "POST", "/deposit?id=c&amount=1").statusCode(), 503)
    assertEquals(call(p, "POST", "/withdraw?id=c&amount=1").statusCode(), 503)
    assertEquals(store.events.size, 2)
    val log = buf.toString(StandardCharsets.UTF_8)
    assert(log.contains("recovery failed") && log.contains("journal entry 1 (id b)"), log)
    assert(!log.contains("amount"), log)
    r.close()

  test("a recovered service is ready"):
    val r = Main.build(cfg(), quiet())
    assertEquals(call(r.port(), "GET", "/readyz").statusCode(), 200)
    val metrics = call(r.port(), "GET", "/metrics").body().nn
    assert(metrics.contains("\nsvc_ready 1\n") && metrics.contains("\nsvc_recovery_failed 0\n"), metrics)
    r.close()
