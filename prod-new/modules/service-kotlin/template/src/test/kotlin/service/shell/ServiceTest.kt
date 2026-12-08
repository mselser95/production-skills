package service.shell

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayOutputStream
import java.io.PrintStream
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse

class ServiceTest {
    private fun call(
        port: Int,
        method: String,
        path: String,
        vararg headers: String,
    ): HttpResponse<String> {
        val b =
            HttpRequest
                .newBuilder(URI.create("http://127.0.0.1:$port$path"))
                .method(method, HttpRequest.BodyPublishers.noBody())
        if (headers.isNotEmpty()) {
            b.headers(*headers)
        }
        return HttpClient.newHttpClient().send(b.build(), HttpResponse.BodyHandlers.ofString())
    }

    private fun quiet(): Logs = Logs(PrintStream(ByteArrayOutputStream()))

    @Test
    fun servesHealthReadinessWritesMetricsAndDrains() {
        val buf = ByteArrayOutputStream()
        val cfg = Config.from(mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "0", "SVC_REVISION" to "t1"))
        val r = build(cfg, Logs(PrintStream(buf, true, Charsets.UTF_8)))
        val p = r.port()
        assertEquals(200, call(p, "GET", "/healthz").statusCode())
        assertEquals(200, call(p, "GET", "/readyz").statusCode())
        assertEquals(200, call(p, "POST", "/deposit?id=a&amount=5").statusCode())
        assertEquals(200, call(p, "POST", "/deposit?id=a&amount=5").statusCode())
        assertEquals(409, call(p, "POST", "/withdraw?id=b&amount=6").statusCode())
        assertEquals(400, call(p, "POST", "/deposit?id=c&amount=x").statusCode())
        assertEquals(405, call(p, "GET", "/deposit?id=d&amount=1").statusCode())
        assertEquals(404, call(p, "GET", "/nope").statusCode())
        assertEquals("5\n", call(p, "GET", "/balance").body())
        val metrics = call(p, "GET", "/metrics").body()
        assertTrue(metrics.contains("svc_build_info{revision=\"t1\"} 1"), metrics)
        assertTrue(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 1.0"))
        assertTrue(metrics.contains("svc_commands_total{command=\"deposit\",outcome=\"duplicate\"} 1.0"))
        assertTrue(metrics.contains("svc_ledger_balance_minor 5.0"))
        r.close()
        r.close()
        assertTrue(buf.toString(Charsets.UTF_8).contains("\"msg\":\"started\""))
    }

    @Test
    fun readinessFlipsToUnavailableWhileDraining() {
        val cfg = Config.from(mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "0"))
        val r = build(cfg, quiet())
        val p = r.port()
        r.drainStartForTest()
        assertEquals(503, call(p, "GET", "/readyz").statusCode())
        assertEquals(200, call(p, "GET", "/healthz").statusCode())
        r.close()
    }

    @Test
    fun anIncomingTraceparentIsContinuedAndReturned() {
        val cfg = Config.from(mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "0"))
        val r = build(cfg, quiet())
        val trace = "0af7651916cd43dd8448eb211c80319c"
        val resp = call(r.port(), "GET", "/healthz", "traceparent", "00-$trace-b7ad6b7169203331-01")
        val tp = resp.headers().firstValue("traceparent").orElse("")
        assertTrue(tp.startsWith("00-$trace-"), tp)
        r.close()
    }

    @Test
    fun logsEscapeQuotesAndControlCharacters() {
        val buf = ByteArrayOutputStream()
        Logs(PrintStream(buf, true, Charsets.UTF_8)).info("a\"b\n", mapOf("k" to "\\"))
        val line = buf.toString(Charsets.UTF_8)
        assertTrue(line.contains("\"msg\":\"a\\\"b\\u000a\""), line)
        assertTrue(line.contains("\"k\":\"\\\\\""), line)
    }
}
