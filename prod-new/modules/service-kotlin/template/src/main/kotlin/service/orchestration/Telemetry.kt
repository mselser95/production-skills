package service.orchestration

import service.core.Outcome

/** Port: tracing and metrics as the orchestration needs them; the shell binds it to a real backend. */
interface Telemetry {
    /** Runs the body inside a span of that name, parented to the current trace context. */
    fun <T> span(
        name: String,
        body: () -> T,
    ): T

    /** Counts one command by its kind (deposit, withdraw) and outcome. */
    fun command(
        command: String,
        outcome: Outcome,
    )

    /** Counts one command whose journal append threw: nothing was applied, the state is unchanged. */
    fun commandFailed(command: String)

    /** Publishes the balance after the last applied command. */
    fun balance(minorUnits: Long)
}
