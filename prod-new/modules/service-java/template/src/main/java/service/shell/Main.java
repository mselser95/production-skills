package service.shell;

import java.io.IOException;
import java.util.Map;
import service.orchestration.LedgerService;

/** Composition root: builds the service from a Config and wires graceful shutdown. */
public final class Main {
  private Main() {}

  /** A running service; close() drains: readiness off, wait, stop the listener, flush telemetry. */
  public static final class Running implements AutoCloseable {
    private final HttpApi api;
    private final Observability obs;
    private final long drainMillis;
    private boolean closed;

    Running(HttpApi api, Observability obs, long drainMillis) {
      this.api = api;
      this.obs = obs;
      this.drainMillis = drainMillis;
    }

    public int port() {
      return api.port();
    }

    void drainStartForTest() {
      api.drainStart();
    }

    @Override
    public synchronized void close() {
      if (closed) {
        return;
      }
      closed = true;
      api.drainStart();
      try {
        Thread.sleep(drainMillis);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
      api.stop(1);
      obs.close();
    }
  }

  public static Running build(Config config, Logs logs) throws IOException {
    Observability obs = Observability.create(config);
    LedgerService ledger = new LedgerService(new MemoryStore(), obs);
    HttpApi api = new HttpApi(config, ledger, obs, logs);
    api.start();
    logs.info(
        "started", Map.of("port", Integer.toString(api.port()), "revision", config.revision()));
    return new Running(api, obs, config.drainMillis());
  }

  public static void main(String[] args) throws IOException {
    Logs logs = new Logs(System.out);
    Config config = Config.fromEnvironment();
    Running running = build(config, logs);
    Runtime.getRuntime()
        .addShutdownHook(
            Thread.ofPlatform()
                .name("shutdown")
                .unstarted(() -> {
                  logs.info("stopping", Map.of());
                  running.close();
                }));
  }
}
