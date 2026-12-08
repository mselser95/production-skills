package service.shell;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.Map;
import org.junit.jupiter.api.Test;

class ConfigTest {
  @Test
  void defaultsAndOverrides() {
    Config d = Config.from(Map.of());
    assertEquals(8080, d.port());
    assertEquals("127.0.0.1", d.host());
    assertNull(d.otlpEndpoint());
    Config o = Config.from(Map.of("SVC_PORT", "9", "OTEL_EXPORTER_OTLP_ENDPOINT", "http://x:4317"));
    assertEquals(9, o.port());
    assertEquals("http://x:4317", o.otlpEndpoint());
  }

  @Test
  void theErrorNamesTheVariableAndNeverTheValue() {
    Config.ConfigException e =
        assertThrows(Config.ConfigException.class, () -> Config.from(Map.of("SVC_PORT", "s3cr3t")));
    String msg = String.valueOf(e.getMessage());
    assertTrue(msg.contains("SVC_PORT"));
    assertFalse(msg.contains("s3cr3t"));
    assertThrows(Config.ConfigException.class, () -> Config.from(Map.of("SVC_PORT", "70000")));
  }

  @Test
  void aDrainNotShorterThanTheShutdownTimeoutIsRefused() {
    assertThrows(
        Config.ConfigException.class,
        () -> Config.from(Map.of("SVC_DRAIN_MILLIS", "5000", "SVC_SHUTDOWN_MILLIS", "5000")));
    assertThrows(
        Config.ConfigException.class, () -> Config.from(Map.of("SVC_DRAIN_MILLIS", "20000")));
    assertEquals(
        4999,
        Config.from(Map.of("SVC_DRAIN_MILLIS", "4999", "SVC_SHUTDOWN_MILLIS", "5000"))
            .drainMillis());
  }

  @Test
  void theIdempotencyWindowDefaultsAndIsBounded() {
    assertEquals(100_000, Config.from(Map.of()).idempotencyWindow());
    assertEquals(5, Config.from(Map.of("SVC_IDEMPOTENCY_WINDOW", "5")).idempotencyWindow());
    assertThrows(
        Config.ConfigException.class, () -> Config.from(Map.of("SVC_IDEMPOTENCY_WINDOW", "0")));
    assertThrows(
        Config.ConfigException.class,
        () -> Config.from(Map.of("SVC_IDEMPOTENCY_WINDOW", "1000001")));
  }
}
