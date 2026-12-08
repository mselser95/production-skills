package service.shell

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class ConfigTest {
    @Test
    fun defaultsAndOverrides() {
        val d = Config.from(mapOf())
        assertEquals(8080, d.port)
        assertEquals("127.0.0.1", d.host)
        assertNull(d.otlpEndpoint)
        val o = Config.from(mapOf("SVC_PORT" to "9", "OTEL_EXPORTER_OTLP_ENDPOINT" to "http://x:4317"))
        assertEquals(9, o.port)
        assertEquals("http://x:4317", o.otlpEndpoint)
    }

    @Test
    fun theErrorNamesTheVariableAndNeverTheValue() {
        val e = assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_PORT" to "s3cr3t")) }
        val msg = e.message.orEmpty()
        assertTrue(msg.contains("SVC_PORT"))
        assertFalse(msg.contains("s3cr3t"))
        assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_PORT" to "70000")) }
    }

    @Test
    fun aDrainNotShorterThanTheShutdownTimeoutIsRefused() {
        assertThrows(ConfigException::class.java) {
            Config.from(mapOf("SVC_DRAIN_MILLIS" to "5000", "SVC_SHUTDOWN_MILLIS" to "5000"))
        }
        assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_DRAIN_MILLIS" to "20000")) }
        assertEquals(
            4999,
            Config.from(mapOf("SVC_DRAIN_MILLIS" to "4999", "SVC_SHUTDOWN_MILLIS" to "5000")).drainMillis,
        )
    }

    @Test
    fun anUnsetEnvironmentIsNotAnError() {
        // the boundary is a Map<String, String>: a variable that is absent reads as the default, never as a null
        assertEquals("dev", Config.from(mapOf()).revision)
        assertNull(Config.from(mapOf("OTEL_EXPORTER_OTLP_ENDPOINT" to "")).otlpEndpoint)
    }

    @Test
    fun theIdempotencyWindowHasADefaultAndABound() {
        assertEquals(100_000, Config.from(mapOf()).idempotencyWindow)
        assertEquals(7, Config.from(mapOf("SVC_IDEMPOTENCY_WINDOW" to "7")).idempotencyWindow)
        assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_IDEMPOTENCY_WINDOW" to "0")) }
        assertEquals(1_000_000, Config.from(mapOf("SVC_IDEMPOTENCY_WINDOW" to "1000000")).idempotencyWindow)
        assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_IDEMPOTENCY_WINDOW" to "1000001")) }
        assertThrows(ConfigException::class.java) { Config.from(mapOf("SVC_IDEMPOTENCY_WINDOW" to "10000000")) }
    }
}
