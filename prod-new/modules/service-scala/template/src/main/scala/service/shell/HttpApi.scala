package service.shell

import com.sun.net.httpserver.{HttpExchange, HttpServer}
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import scala.util.control.NonFatal

import service.core.{Event, Kind, Outcome}
import service.orchestration.LedgerService

/** The HTTP surface on the JDK's built-in server, one virtual thread per request. Routes: GET /healthz (liveness), GET
  * /readyz (readiness, 503 while draining), GET /metrics (Prometheus text), GET /balance, POST /deposit and /withdraw
  * with query parameters id and amount. An incoming W3C traceparent becomes the parent of the request span and the
  * response carries the span's own traceparent. A failing request answers 500 and changes nothing: the ledger is not
  * touched by the handler's failure.
  */
final class HttpApi(config: Config, ledger: LedgerService, obs: Observability, logs: Logs):
  private val server = HttpServer.create(InetSocketAddress(config.host, config.port), 0).nn
  private val ready = AtomicBoolean(true)

  server.setExecutor(Executors.newVirtualThreadPerTaskExecutor())
  server.createContext("/", (ex: HttpExchange) => handle(ex))
  obs.metrics.bindReadiness(() => ledger.recovered && ready.get(), () => ledger.recoveryFailed)

  def start(): Unit = server.start()

  def port(): Int = server.getAddress.nn.getPort

  /** Flips readiness first so a load balancer stops sending before the listener closes. */
  def drainStart(): Unit = ready.set(false)

  def stop(graceSeconds: Int): Unit = server.stop(graceSeconds)

  private def handle(ex: HttpExchange): Unit =
    val path = ex.getRequestURI.nn.getPath.nn
    val method = ex.getRequestMethod.nn
    val context = Trace.fromHeader(Option(ex.getRequestHeaders.nn.getFirst("traceparent")))
    try
      ex.getResponseHeaders.nn.set("traceparent", context.header)
      obs.serverSpan(s"http $method ${HttpApi.routeName(path)}", context)(route(ex, method, path))
      logs.info(
        "request",
        Map(
          "method" -> method,
          "path" -> HttpApi.routeName(path),
          "trace_id" -> context.traceId,
          "span_id" -> context.spanId
        )
      )
    catch
      case NonFatal(e) =>
        logs.error("request failed", Map("path" -> path, "error" -> e.getClass.getSimpleName.nn))
        reply(ex, 500, "internal error\n")
    finally ex.close()

  private def route(ex: HttpExchange, method: String, path: String): Unit =
    path match
      case "/healthz" => reply(ex, 200, "ok\n")
      case "/readyz"  =>
        if !ledger.recovered then reply(ex, 503, "not recovered\n")
        else if ready.get() then reply(ex, 200, "ready\n")
        else reply(ex, 503, "draining\n")
      case "/metrics" => reply(ex, 200, obs.metrics.scrape())
      case "/balance" =>
        if ledger.recovered then reply(ex, 200, s"${ledger.balance}\n") else reply(ex, 503, "not recovered\n")
      case "/deposit" | "/withdraw" =>
        if method != "POST" then reply(ex, 405, "method not allowed\n")
        else if !ledger.recovered then reply(ex, 503, "not recovered\n")
        else write(ex, if path == "/deposit" then Kind.Deposit else Kind.Withdraw)
      case _ => reply(ex, 404, "not found\n")

  private def write(ex: HttpExchange, kind: Kind): Unit =
    val q = HttpApi.parse(Option(ex.getRequestURI.nn.getRawQuery).getOrElse(""))
    val amount = q.getOrElse("amount", "").toLongOption.getOrElse(-1L)
    val outcome = ledger.apply(Event(q.getOrElse("id", ""), kind, amount))
    val status = outcome match
      case Outcome.Applied | Outcome.Duplicate => 200
      case Outcome.Rejected                    => 409
      case Outcome.Invalid                     => 400
    reply(ex, status, outcome.label + "\n")

  private def reply(ex: HttpExchange, status: Int, body: String): Unit =
    val bytes = body.getBytes(StandardCharsets.UTF_8).nn
    ex.getResponseHeaders.nn.set("Content-Type", "text/plain; charset=utf-8")
    ex.sendResponseHeaders(status, bytes.length.toLong)
    val out = ex.getResponseBody.nn
    try out.write(bytes)
    finally out.close()

object HttpApi:
  private val MaxQuery = 512
  private val Routes = Set("/healthz", "/readyz", "/metrics", "/balance", "/deposit", "/withdraw")

  private def routeName(path: String): String = if Routes.contains(path) then path else "other"

  private[shell] def parse(query: String): Map[String, String] =
    if query.length > MaxQuery then Map.empty
    else
      query
        .split("&")
        .iterator
        .flatMap: pair =>
          val eq = pair.indexOf('=')
          if eq > 0 then Some(pair.substring(0, eq) -> pair.substring(eq + 1)) else None
        .foldLeft(Map.empty[String, String]): (acc, kv) =>
          if acc.contains(kv._1) then acc else acc + kv
