package service.shell

import java.nio.file.{Files, Path}
import scala.collection.mutable
import service.core.{Event, Kind}
import service.orchestration.{EventStore, LedgerService}

/** The checked-in observability registries (two yaml files) and what the running code emits must agree, both ways. */
class ObservabilityContractSuite extends munit.FunSuite:
  private def declared(file: String): Set[String] =
    "(?m)^- name: (.+)$".r.findAllMatchIn(Files.readString(Path.of(file))).map(_.group(1).nn.trim).toSet

  test("scraped series and emitted spans equal the declared ones"):
    val spans = mutable.ArrayBuffer.empty[String]
    val obs = Observability(Metrics("t"), s => spans += s.name)
    val s = LedgerService(MemoryStore(), obs)
    assert(s.recover(Vector.empty).isRight)
    s.apply(Event("a", Kind.Deposit, 3))
    s.apply(Event("b", Kind.Withdraw, 1))
    val series = obs.metrics
      .scrape()
      .linesIterator
      .filter(l => !l.startsWith("#") && l.nonEmpty)
      .map(_.takeWhile(c => c != ' ' && c != '{'))
      .toSet
    assertEquals(series, declared("observability/emitted-metrics.yaml"))
    assertEquals(spans.toSet, declared("observability/spans.yaml") - "http route")

  test("a journal failure is counted as a failed command and nothing else"):
    val obs = Observability(Metrics("t"), SpanSink.Discard)
    val failing = new EventStore:
      def append(event: Event): Unit = throw IllegalStateException("disk")
      def events: Vector[Event] = Vector.empty
    val s = LedgerService(failing, obs)
    assert(s.recover(Vector.empty).isRight)
    intercept[IllegalStateException](s.apply(Event("a", Kind.Deposit, 3)))
    val text = obs.metrics.scrape()
    assert(text.contains("""svc_commands_total{command="deposit",outcome="failed"} 1"""))
    assert(text.contains("""svc_commands_total{command="deposit",outcome="applied"} 0"""))
    assertEquals(s.balance, 0L)
