package service.shell

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.orchestration.LedgerService
import java.io.ByteArrayOutputStream
import java.io.PrintStream
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse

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

    private fun withApi(body: (LedgerService, Int) -> Unit) {
        val cfg = Config.from(mapOf("SVC_PORT" to "0", "SVC_DRAIN_MILLIS" to "0"))
        val obs = Observability.create(cfg)
        val ledger = LedgerService(MemoryStore(), obs)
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
            assertEquals(200, get(port, "/healthz").statusCode())
            ledger.recover(listOf(Event("a", Kind.DEPOSIT, 5)))
            assertEquals(200, get(port, "/readyz").statusCode())
            assertEquals("5\n", get(port, "/balance").body())
        }
        withApi { ledger, port ->
            assertThrows(IllegalStateException::class.java) { ledger.recover(listOf(Event("w", Kind.WITHDRAW, 5))) }
            assertEquals(503, get(port, "/readyz").statusCode())
            assertEquals(200, get(port, "/healthz").statusCode())
            assertEquals(500, get(port, "/balance").statusCode())
        }
    }
}
