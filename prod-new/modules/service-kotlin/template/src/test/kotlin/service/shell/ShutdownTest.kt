package service.shell

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import service.orchestration.LedgerService
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.PrintStream
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.time.Duration
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class ShutdownTest {
    private fun get(
        c: HttpClient,
        port: Int,
        path: String,
    ): HttpResponse<String> =
        c.send(
            HttpRequest.newBuilder(URI.create("http://127.0.0.1:$port$path")).timeout(Duration.ofSeconds(5)).build(),
            HttpResponse.BodyHandlers.ofString(),
        )

    @Test
    fun aRequestInFlightAcrossShutdownCompletesReadinessDropsFirstAndNewConnectionsAreRefused() {
        val cfg =
            Config.from(
                mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "1500", "SVC_SHUTDOWN_MILLIS" to "8000"),
            )
        val logs = Logs(PrintStream(ByteArrayOutputStream()))
        val inStore = CountDownLatch(1)
        val release = CountDownLatch(1)
        val obs = Observability.create(cfg)
        val ledger =
            LedgerService(
                {
                    inStore.countDown()
                    try {
                        release.await(10, TimeUnit.SECONDS)
                    } catch (ex: InterruptedException) {
                        Thread.currentThread().interrupt()
                    }
                },
                obs,
            )
        ledger.recover(emptyList())
        val api = HttpApi(cfg, ledger, obs, logs)
        api.start()
        val running = Running(api, obs, cfg.drainMillis, cfg.shutdownMillis)
        val port = running.port()
        val client = HttpClient.newHttpClient()
        val inFlight =
            CompletableFuture.supplyAsync {
                try {
                    client.send(
                        HttpRequest
                            .newBuilder(URI.create("http://127.0.0.1:$port/deposit?id=slow&amount=3"))
                            .POST(HttpRequest.BodyPublishers.noBody())
                            .timeout(Duration.ofSeconds(20))
                            .build(),
                        HttpResponse.BodyHandlers.ofString(),
                    )
                } catch (e: IOException) {
                    throw IllegalStateException(e)
                } catch (e: InterruptedException) {
                    throw IllegalStateException(e)
                }
            }
        assertTrue(inStore.await(5, TimeUnit.SECONDS), "the request must be inside the handler")
        val closing = CompletableFuture.runAsync { running.close() }
        var ready = 200
        var i = 0
        while (i < 40 && ready == 200) {
            ready = get(client, port, "/readyz").statusCode()
            if (ready == 200) {
                Thread.sleep(50)
            }
            i++
        }
        assertEquals(503, ready, "readiness must drop first, while the listener still answers")
        assertFalse(inFlight.isDone, "the held request must still be in flight")
        release.countDown()
        val done = inFlight.get(15, TimeUnit.SECONDS)
        assertEquals(200, done.statusCode())
        assertEquals("applied\n", done.body())
        closing.get(15, TimeUnit.SECONDS)
        assertEquals(3, ledger.balance())
        assertThrows(IOException::class.java) { get(HttpClient.newHttpClient(), port, "/healthz") }
    }
}
