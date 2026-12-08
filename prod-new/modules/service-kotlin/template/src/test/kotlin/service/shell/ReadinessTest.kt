package service.shell

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.orchestration.LedgerService
import service.orchestration.Telemetry
import java.io.ByteArrayOutputStream
import java.io.PrintStream
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.time.Duration
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class ReadinessTest {
    private fun get(
        port: Int,
        path: String,
    ): HttpResponse<String> =
        HttpClient
            .newHttpClient()
            .send(
                HttpRequest.newBuilder(URI.create("http://127.0.0.1:$port$path")).build(),
                HttpResponse.BodyHandlers.ofString(),
            )

    private fun post(
        port: Int,
        path: String,
    ): HttpResponse<String> =
        HttpClient
            .newHttpClient()
            .send(
                HttpRequest
                    .newBuilder(URI.create("http://127.0.0.1:$port$path"))
                    .timeout(Duration.ofSeconds(3))
                    .POST(HttpRequest.BodyPublishers.noBody())
                    .build(),
                HttpResponse.BodyHandlers.ofString(),
            )

    /** Recovery reports the rebuilt balance as its last step: this blocks there, so recovery is "in progress" for as long as the test wants. */
    private class Gated(
        private val inner: Telemetry,
        private val entered: CountDownLatch,
        private val release: CountDownLatch,
    ) : Telemetry by inner {
        override fun balance(minorUnits: Long) {
            entered.countDown()
            release.await(10, TimeUnit.SECONDS)
            inner.balance(minorUnits)
        }
    }

    private fun withApi(
        gate: Pair<CountDownLatch, CountDownLatch>? = null,
        body: (LedgerService, Int) -> Unit,
    ) {
        val cfg = Config.from(mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "0"))
        val obs = Observability.create(cfg)
        val telemetry: Telemetry = if (gate == null) obs else Gated(obs, gate.first, gate.second)
        val ledger = LedgerService(MemoryStore(), telemetry)
        val api = HttpApi(cfg, ledger, obs, Logs(PrintStream(ByteArrayOutputStream())))
        api.start()
        try {
            body(ledger, api.port())
        } finally {
            api.stop(0)
            obs.close()
        }
    }

    @Test
    fun readinessIsFalseBeforeRecoveryTrueAfterItAndFalseAfterAFailedOne() {
        withApi { ledger, port ->
            assertEquals(503, get(port, "/readyz").statusCode())
            assertEquals("recovering\n", get(port, "/readyz").body())
            assertEquals(200, get(port, "/healthz").statusCode())
            assertTrue(get(port, "/metrics").body().contains("\nsvc_ready 0.0\n"))
            assertTrue(get(port, "/metrics").body().contains("\nsvc_recovery_failed 0.0\n"))
            ledger.recover(listOf(Event("a", Kind.DEPOSIT, 5)))
            assertEquals(200, get(port, "/readyz").statusCode())
            assertTrue(get(port, "/metrics").body().contains("\nsvc_ready 1.0\n"))
            assertTrue(get(port, "/metrics").body().contains("\nsvc_recovery_failed 0.0\n"))
            assertEquals("5\n", get(port, "/balance").body())
            // an embedder's second recover is refused and takes nothing down
            assertThrows(IllegalStateException::class.java) { ledger.recover(emptyList()) }
            assertEquals(200, get(port, "/readyz").statusCode())
            assertEquals(200, post(port, "/deposit?id=b&amount=1").statusCode())
        }
        withApi { ledger, port ->
            assertThrows(IllegalStateException::class.java) { ledger.recover(listOf(Event("w", Kind.WITHDRAW, 5))) }
            assertEquals(503, get(port, "/readyz").statusCode())
            assertEquals("recovery failed\n", get(port, "/readyz").body())
            assertEquals(200, get(port, "/healthz").statusCode())
            assertTrue(get(port, "/metrics").body().contains("\nsvc_ready 0.0\n"))
            assertTrue(get(port, "/metrics").body().contains("\nsvc_recovery_failed 1.0\n"))
            assertEquals(503, get(port, "/balance").statusCode())
            val refused = post(port, "/deposit?id=x&amount=1")
            assertEquals(503, refused.statusCode())
            assertEquals("unavailable\n", refused.body())
        }
    }

    @Test
    fun aCommandSentWhileRecoveryIsRunningGetsA503AndChangesNothingThenAppliesOnce() {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        withApi(Pair(entered, release)) { ledger, port ->
            val recovering = CompletableFuture.runAsync { ledger.recover(emptyList()) }
            try {
                assertTrue(entered.await(10, TimeUnit.SECONDS))
                assertEquals(503, post(port, "/deposit?id=a&amount=5").statusCode())
                assertEquals(503, get(port, "/balance").statusCode())
                assertEquals(503, get(port, "/readyz").statusCode())
                assertEquals(200, get(port, "/healthz").statusCode())
            } finally {
                release.countDown()
            }
            recovering.get(10, TimeUnit.SECONDS)
            assertEquals("0\n", get(port, "/balance").body())
            assertEquals(200, post(port, "/deposit?id=a&amount=5").statusCode())
            assertEquals("5\n", get(port, "/balance").body())
            assertEquals("duplicate\n", post(port, "/deposit?id=a&amount=5").body())
        }
    }
}
