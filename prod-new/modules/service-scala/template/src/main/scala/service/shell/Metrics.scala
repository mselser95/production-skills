package service.shell

import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import scala.jdk.CollectionConverters.*

import service.core.Outcome

/** The metric registry and its Prometheus text exposition. Series: `svc_build_info{revision}`,
  * `svc_commands_total{command,outcome}`, `svc_ledger_balance_minor`, `svc_ready` and `svc_recovery_failed`; the
  * checked-in manifest `observability/emitted-metrics.yaml` is compared with the scrape by a test, in both directions.
  */
final class Metrics(revision: String):
  private val commands = ConcurrentHashMap[(String, String), AtomicLong]()
  private val balance = AtomicLong(0L)
  // readiness as /readyz answers it, read at scrape time; the shell binds both once the HTTP API exists (until then: not ready)
  @volatile private var readySource: () => Boolean = () => false
  @volatile private var failedSource: () => Boolean = () => false

  for
    command <- Seq("deposit", "withdraw")
    outcome <- Outcome.values.map(_.label) :+ Metrics.Failed
  do commands.put((command, outcome), AtomicLong(0L))

  def command(command: String, outcome: String): Unit =
    commands.computeIfAbsent((command, outcome), _ => AtomicLong(0L)).incrementAndGet()
    ()

  def setBalance(minorUnits: Long): Unit = balance.set(minorUnits)

  /** Binds the two readiness gauges: `ready` is true exactly when /readyz answers 200, `failed` after a recovery that
    * failed.
    */
  def bindReadiness(ready: () => Boolean, failed: () => Boolean): Unit =
    readySource = ready
    failedSource = failed

  def scrape(): String =
    val series = commands.asScala.toSeq.sortBy(_._1).map { case ((command, outcome), n) =>
      "svc_commands_total{command=" + Metrics.quoted(command) + ",outcome=" + Metrics.quoted(
        outcome
      ) + "} " + n.get + "\n"
    }
    "# TYPE svc_build_info gauge\n" +
      "svc_build_info{revision=" + Metrics.quoted(revision) + "} 1\n" +
      "# TYPE svc_commands_total counter\n" +
      series.mkString +
      "# TYPE svc_ledger_balance_minor gauge\n" +
      "svc_ledger_balance_minor " + balance.get + "\n" +
      "# TYPE svc_ready gauge\n" +
      "svc_ready " + (if readySource() then 1 else 0) + "\n" +
      "# TYPE svc_recovery_failed gauge\n" +
      "svc_recovery_failed " + (if failedSource() then 1 else 0) + "\n"

object Metrics:
  val Failed = "failed"

  private def quoted(value: String): String =
    "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\""
