package service.orchestration;

import java.util.function.Supplier;
import service.core.Outcome;

/**
 * Port: tracing and metrics as the orchestration needs them; the shell binds it to a real backend.
 */
public interface Telemetry {
  /** Runs the body inside a span of that name, parented to the current trace context. */
  <T> T span(String name, Supplier<T> body);

  /** Counts one command by its kind (deposit, withdraw) and outcome. */
  void command(String command, Outcome outcome);

  /** Counts one command whose journal append threw: nothing was applied, the state is unchanged. */
  void commandFailed(String command);

  /** Publishes the balance after the last applied command. */
  void balance(long minorUnits);
}
