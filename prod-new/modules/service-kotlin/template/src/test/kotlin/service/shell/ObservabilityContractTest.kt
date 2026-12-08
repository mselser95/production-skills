package service.shell

import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator
import io.opentelemetry.context.propagation.ContextPropagators
import io.opentelemetry.sdk.OpenTelemetrySdk
import io.opentelemetry.sdk.testing.exporter.InMemorySpanExporter
import io.opentelemetry.sdk.trace.SdkTracerProvider
import io.opentelemetry.sdk.trace.export.SimpleSpanProcessor
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.orchestration.LedgerService
import java.nio.file.Files
import java.nio.file.Path
import java.util.TreeSet

/** The checked-in observability registries (two yaml files) and what the running code emits must agree, both ways. */
class ObservabilityContractTest {
    private fun declared(file: String): MutableSet<String> {
        val names = TreeSet<String>()
        val re = Regex("^- name: (.+)$", RegexOption.MULTILINE)
        for (m in re.findAll(Files.readString(Path.of(file)))) {
            names.add(m.groupValues[1].trim())
        }
        return names
    }

    @Test
    fun scrapedSeriesAndEmittedSpansEqualTheDeclaredOnes() {
        val spans = InMemorySpanExporter.create()
        val provider = SdkTracerProvider.builder().addSpanProcessor(SimpleSpanProcessor.create(spans)).build()
        val sdk =
            OpenTelemetrySdk
                .builder()
                .setTracerProvider(provider)
                .setPropagators(ContextPropagators.create(W3CTraceContextPropagator.getInstance()))
                .build()
        val obs = Observability(Config.from(mapOf()), sdk)
        val s = LedgerService({}, obs)
        s.recover(emptyList())
        s.apply(Event("a", Kind.DEPOSIT, 3))
        s.apply(Event("b", Kind.WITHDRAW, 1))
        val series = TreeSet<String>()
        for (line in obs.scrape().split("\n")) {
            if (!line.startsWith("#") && line.isNotBlank()) {
                val name = line.split(' ', '{')[0]
                if (!name.endsWith("_created")) {
                    series.add(name)
                }
            }
        }
        assertEquals(declared("observability/emitted-metrics.yaml"), series)
        val emitted = TreeSet<String>()
        for (d in spans.finishedSpanItems) {
            emitted.add(d.name)
        }
        val want = declared("observability/spans.yaml")
        want.remove("http route")
        assertEquals(want, emitted)
        obs.close()
    }

    @Test
    fun aJournalFailureIsCountedAsAFailedCommandAndNothingElse() {
        val obs =
            Observability(
                Config.from(mapOf()),
                OpenTelemetrySdk.builder().setTracerProvider(SdkTracerProvider.builder().build()).build(),
            )
        val s = LedgerService({ throw IllegalStateException("disk") }, obs)
        s.recover(emptyList())
        assertThrows(IllegalStateException::class.java) { s.apply(Event("a", Kind.DEPOSIT, 3)) }
        val text = obs.scrape()
        assertTrue(text.contains("svc_commands_total{command=\"deposit\",outcome=\"failed\"} 1.0"))
        assertTrue(text.contains("svc_commands_total{command=\"deposit\",outcome=\"applied\"} 0.0"))
        assertEquals(0L, s.balance())
        obs.close()
    }
}
