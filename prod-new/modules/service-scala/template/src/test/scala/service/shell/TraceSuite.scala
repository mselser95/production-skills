package service.shell

class TraceSuite extends munit.FunSuite:
  private val trace = "0af7651916cd43dd8448eb211c80319c"

  test("a valid traceparent is continued with a fresh span id"):
    val c = Trace.fromHeader(Some(s"00-$trace-b7ad6b7169203331-01"))
    assertEquals(c.traceId, trace)
    assertEquals(c.parentId, Some("b7ad6b7169203331"))
    assertNotEquals(c.spanId, "b7ad6b7169203331")
    assertEquals(c.header, s"00-$trace-${c.spanId}-01")

  test("a missing, malformed or all-zero traceparent starts a new trace"):
    List(
      None,
      Some("garbage"),
      Some(s"00-${"0" * 32}-b7ad6b7169203331-01"),
      Some(s"00-$trace-${"0" * 16}-01"),
      Some(s"00-${trace.toUpperCase}-b7ad6b7169203331-01")
    ).foreach: h =>
      val c = Trace.fromHeader(h)
      assertEquals(c.parentId, None)
      assertEquals(c.traceId.length, 32)
