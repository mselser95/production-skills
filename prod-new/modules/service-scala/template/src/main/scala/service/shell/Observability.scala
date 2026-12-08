package service.shell

import scala.util.control.NonFatal

import service.core.Outcome
import service.orchestration.Telemetry

/** One finished span: its name, its place in the trace and how it ended. */
final case class FinishedSpan(name: String, context: TraceContext, durationNanos: Long, failed: Boolean)

/** Where finished spans go. The template ships a sink that does nothing: exporting spans (an OpenTelemetry bridge) is a
  * decision of the integrator, and the trace ids already ride on the access log and the response header.
  */
trait SpanSink:
  def finished(span: FinishedSpan): Unit

object SpanSink:
  val Discard: SpanSink = _ => ()

/** Binds the orchestration's Telemetry port: counters and the balance go to Metrics, spans are children of the trace
  * context the HTTP edge made current on the request's thread. Span names and metric series are the ones declared in
  * observability/.
  */
final class Observability(val metrics: Metrics, sink: SpanSink) extends Telemetry:
  private val current = ThreadLocal.withInitial[Option[TraceContext]](() => None)

  /** Runs the body with `context` as the current trace context of this thread. */
  def within[T](context: TraceContext)(body: => T): T =
    val previous = current.get().nn
    current.set(Some(context))
    try body
    finally current.set(previous)

  /** A span of that name: a child of the current context, or the root of a new trace. */
  def span[T](name: String)(body: => T): T =
    val parent = current.get().nn
    run(name, parent.map(_.child()).getOrElse(Trace.fresh()))(body)

  /** The server span of one request: its context is the one made from the incoming header. */
  def serverSpan[T](name: String, context: TraceContext)(body: => T): T = run(name, context)(body)

  private def run[T](name: String, context: TraceContext)(body: => T): T =
    val start = System.nanoTime()
    var failed = false
    try within(context)(body)
    catch
      case NonFatal(e) =>
        failed = true
        throw e
    finally sink.finished(FinishedSpan(name, context, System.nanoTime() - start, failed))

  def command(command: String, outcome: Outcome): Unit = metrics.command(command, outcome.label)

  def commandFailed(command: String): Unit = metrics.command(command, Metrics.Failed)

  def balance(minorUnits: Long): Unit = metrics.setBalance(minorUnits)
