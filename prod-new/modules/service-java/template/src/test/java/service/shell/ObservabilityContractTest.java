package service.shell;

import static org.junit.jupiter.api.Assertions.assertEquals;

import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator;
import io.opentelemetry.context.propagation.ContextPropagators;
import io.opentelemetry.sdk.OpenTelemetrySdk;
import io.opentelemetry.sdk.testing.exporter.InMemorySpanExporter;
import io.opentelemetry.sdk.trace.SdkTracerProvider;
import io.opentelemetry.sdk.trace.data.SpanData;
import io.opentelemetry.sdk.trace.export.SimpleSpanProcessor;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import service.core.Event;
import service.core.Event.Kind;
import service.orchestration.LedgerService;

/** The checked-in observability/*.yaml and what the running code emits must agree, both ways. */
class ObservabilityContractTest {
  private static Set<String> declared(String file) throws IOException {
    Set<String> names = new TreeSet<>();
    Matcher m =
        Pattern.compile("^- name: (.+)$", Pattern.MULTILINE)
            .matcher(Files.readString(Path.of(file)));
    while (m.find()) {
      names.add(m.group(1).trim());
    }
    return names;
  }

  @Test
  void scrapedSeriesAndEmittedSpansEqualTheDeclaredOnes() throws IOException {
    InMemorySpanExporter spans = InMemorySpanExporter.create();
    OpenTelemetrySdk sdk =
        OpenTelemetrySdk.builder()
            .setTracerProvider(
                SdkTracerProvider.builder()
                    .addSpanProcessor(SimpleSpanProcessor.create(spans))
                    .build())
            .setPropagators(ContextPropagators.create(W3CTraceContextPropagator.getInstance()))
            .build();
    Observability obs = new Observability(Config.from(Map.of()), sdk);
    LedgerService s = new LedgerService(e -> {}, obs);
    s.recover(java.util.List.of());
    s.apply(new Event("a", Kind.DEPOSIT, 3));
    s.apply(new Event("b", Kind.WITHDRAW, 1));

    Set<String> series = new TreeSet<>();
    for (String line : obs.scrape().split("\n", -1)) {
      if (!line.startsWith("#") && !line.isBlank()) {
        String name = line.split("[ {]", -1)[0];
        if (!name.endsWith("_created")) {
          series.add(name);
        }
      }
    }
    assertEquals(declared("observability/emitted-metrics.yaml"), series);

    Set<String> emitted = new TreeSet<>();
    for (SpanData d : spans.getFinishedSpanItems()) {
      emitted.add(d.getName());
    }
    Set<String> want = declared("observability/spans.yaml");
    want.remove("http route");
    assertEquals(want, emitted);
    obs.close();
  }
}
