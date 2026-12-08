package service.orchestration

import service.core.Outcome

/** Port: tracing and metrics as the orchestration needs them; the shell binds it to a real backend. */
trait Telemetry:

  /** Runs the body inside a span of that name, parented to the current trace context. */
  def span[T](name: String)(body: => T): T

  /** Counts one command by its kind (deposit, withdraw) and outcome. */
  def command(command: String, outcome: Outcome): Unit

  /** Counts one command whose journal append threw: nothing was applied, the state is unchanged. */
  def commandFailed(command: String): Unit

  /** Publishes the balance after the last applied command. */
  def balance(minorUnits: Long): Unit
