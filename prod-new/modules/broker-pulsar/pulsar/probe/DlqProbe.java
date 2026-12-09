// DlqProbe.java - the consumer-side proof of the live lane: produce, consume, ack, retry (reconsumeLater), nack -> redelivery
// -> dead-letter topic, and the refusals an app role must get. Run INSIDE the pinned broker image, whose own client jars are
// on the classpath (no download, no build step):
//   java -cp '/pulsar/lib/*' /tmp/DlqProbe.java <flow|deny-orders|deny-audit> <serviceUrl> <tokenFile>
// Client API used (docs: https://pulsar.apache.org/docs/4.2.x/client-libraries-java-use/ and
// https://pulsar.apache.org/docs/4.2.x/concepts-messaging/ "Dead letter topic", "Retry letter topic"):
// ConsumerBuilder.enableRetry, deadLetterPolicy(DeadLetterPolicy.builder().maxRedeliverCount/deadLetterTopic/retryLetterTopic),
// negativeAckRedeliveryDelay, Consumer.reconsumeLater(msg, delay, unit), negativeAcknowledge(msg).
// Prints `PROBE <name> ok` or `PROBE <name> FAIL <why>`; exit code 1 on any FAIL. No credential is a literal here.
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.concurrent.TimeUnit;
import org.apache.pulsar.client.api.*;

public class DlqProbe {
  static int fails = 0;
  static void ok(String n) { System.out.println("PROBE " + n + " ok"); }
  static void bad(String n, String why) { fails++; System.out.println("PROBE " + n + " FAIL " + why); }

  static PulsarClient client(String url, String tokenFile) throws Exception {
    String token = new String(Files.readAllBytes(Paths.get(tokenFile))).trim();
    return PulsarClient.builder().serviceUrl(url).authentication(AuthenticationFactory.token(token))
        .operationTimeout(15, TimeUnit.SECONDS).build();
  }

  // expectRefusal: the action must throw; the exception class names the refusal (authorization / topic missing).
  static void refused(String name, PulsarClient c, String topic, boolean produce) {
    try {
      if (produce) { try (Producer<String> p = c.newProducer(Schema.STRING).topic(topic).create()) { p.send("x"); } }
      else { try (Consumer<String> k = c.newConsumer(Schema.STRING).topic(topic).subscriptionName("probe-deny").subscribe()) { k.receive(1, TimeUnit.SECONDS); } }
      bad(name, "was ALLOWED");
    } catch (PulsarClientException e) { ok(name + " (" + e.getClass().getSimpleName() + ")"); }
  }

  public static void main(String[] a) throws Exception {
    String mode = a[0];
    try (PulsarClient c = client(a[1], a[2])) {
      if (mode.equals("deny-orders")) {            // role orders-app: produce+consume on shop/orders ONLY
        refused("orders-app cannot produce to shop/audit", c, "persistent://shop/audit/trail", true);
        refused("orders-app cannot consume from shop/audit", c, "persistent://shop/audit/trail", false);
        refused("orders-app cannot produce to an undeclared topic (no auto-creation)", c, "persistent://shop/orders/not-declared", true);
      } else if (mode.equals("deny-audit")) {      // role audit-reader: consume on shop/audit ONLY
        refused("audit-reader cannot produce to shop/audit", c, "persistent://shop/audit/trail", true);
        refused("audit-reader cannot consume from shop/orders", c, "persistent://shop/orders/events", false);
        try (Consumer<String> k = c.newConsumer(Schema.STRING).topic("persistent://shop/audit/trail").subscriptionName("probe-ok").subscribe()) { ok("audit-reader can consume shop/audit"); }
        catch (Exception e) { bad("audit-reader can consume shop/audit", e.toString()); }
      } else if (mode.equals("flow")) {
        flow(c);
      } else { System.out.println("unknown mode " + mode); System.exit(2); }
    }
    System.exit(fails == 0 ? 0 : 1);
  }

  static void flow(PulsarClient c) throws Exception {
    String base = "persistent://shop/orders/";
    String topic = base + "events", dlq = base + "events-dlq", retry = base + "events-retry";
    // the consumer first (Earliest + a named subscription): messages published before it attaches are still delivered
    Consumer<String> worker = c.newConsumer(Schema.STRING).topic(topic).subscriptionName("worker")
        .subscriptionType(SubscriptionType.Shared).subscriptionInitialPosition(SubscriptionInitialPosition.Earliest)
        .negativeAckRedeliveryDelay(1, TimeUnit.SECONDS).enableRetry(true)
        .deadLetterPolicy(DeadLetterPolicy.builder().maxRedeliverCount(3).deadLetterTopic(dlq).retryLetterTopic(retry).build())
        .subscribe();
    Consumer<String> dlqReader = c.newConsumer(Schema.STRING).topic(dlq).subscriptionName("dlq-audit")
        .subscriptionInitialPosition(SubscriptionInitialPosition.Earliest).subscribe();
    try (Producer<String> p = c.newProducer(Schema.STRING).topic(topic).producerName("probe-producer").create()) {
      p.send("ok-1"); p.send("retry-1"); p.send("poison-1");
      ok("produce 3 messages (schema-enforced STRING)");
    }
    int okAcked = 0, retryRounds = 0, poisonDeliveries = 0; boolean retryDone = false;
    long end = System.currentTimeMillis() + 60_000;
    while (System.currentTimeMillis() < end && !(okAcked == 1 && retryDone && poisonDeliveries >= 4)) {
      Message<String> m = worker.receive(3, TimeUnit.SECONDS);
      if (m == null) continue;
      String v = m.getValue();
      if (v.startsWith("ok-")) { worker.acknowledge(m); okAcked++; }
      else if (v.startsWith("retry-")) {
        if (retryRounds == 0) { retryRounds++; worker.reconsumeLater(m, 1, TimeUnit.SECONDS); }   // first delivery fails: retry topic
        else { worker.acknowledge(m); retryDone = true; }                                          // redelivered from the retry topic: success
      } else if (v.startsWith("poison-")) { poisonDeliveries++; worker.negativeAcknowledge(m); }   // never succeeds
    }
    if (okAcked == 1) ok("consume + ack"); else bad("consume + ack", "acked=" + okAcked);
    if (retryDone) ok("reconsumeLater -> retry topic -> redelivered and acked"); else bad("retry topic", "rounds=" + retryRounds);
    if (poisonDeliveries >= 4) ok("nack redelivered " + poisonDeliveries + " times (1 + maxRedeliverCount 3)"); else bad("nack redelivery", "deliveries=" + poisonDeliveries);
    Message<String> d = null;
    for (int i = 0; i < 10 && d == null; i++) d = dlqReader.receive(3, TimeUnit.SECONDS);
    if (d != null && d.getValue().equals("poison-1")) { dlqReader.acknowledge(d); ok("poison message landed on the dead-letter topic"); }
    else bad("dead-letter topic", d == null ? "nothing arrived" : "got " + d.getValue());
    worker.close(); dlqReader.close();
  }
}
