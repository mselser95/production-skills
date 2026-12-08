package service.shell

class ConfigSuite extends munit.FunSuite:
  private def ok(env: Map[String, String]): Config =
    Config.from(env).fold(error => fail(s"unexpected ${error.variable}"), identity)

  test("defaults and overrides"):
    val d = ok(Map.empty)
    assertEquals(d.port, 8080)
    assertEquals(d.host, "127.0.0.1")
    assertEquals(ok(Map("SVC_PORT" -> "9")).port, 9)

  test("the error names the variable and never the value"):
    val e = Config.from(Map("SVC_PORT" -> "s3cr3t")).left.toOption.get
    assertEquals(e.variable, "SVC_PORT")
    assert(e.message.contains("SVC_PORT"))
    assert(!e.message.contains("s3cr3t"))
    assert(Config.from(Map("SVC_PORT" -> "70000")).isLeft)

  test("a drain not shorter than the shutdown timeout is refused"):
    assert(Config.from(Map("SVC_DRAIN_MILLIS" -> "5000", "SVC_SHUTDOWN_MILLIS" -> "5000")).isLeft)
    assert(Config.from(Map("SVC_DRAIN_MILLIS" -> "20000")).isLeft)
    assertEquals(ok(Map("SVC_DRAIN_MILLIS" -> "4999", "SVC_SHUTDOWN_MILLIS" -> "5000")).drainMillis, 4999L)

  test("an unset environment is not an error"):
    assertEquals(ok(Map.empty).revision, "dev")

  test("the idempotency window has a default and a bound"):
    assertEquals(ok(Map.empty).idempotencyWindow, 100_000)
    assertEquals(ok(Map("SVC_IDEMPOTENCY_WINDOW" -> "7")).idempotencyWindow, 7)
    assert(Config.from(Map("SVC_IDEMPOTENCY_WINDOW" -> "0")).isLeft)
    assertEquals(ok(Map("SVC_IDEMPOTENCY_WINDOW" -> "1000000")).idempotencyWindow, 1_000_000)
    assert(Config.from(Map("SVC_IDEMPOTENCY_WINDOW" -> "1000001")).isLeft)
    assert(Config.from(Map("SVC_IDEMPOTENCY_WINDOW" -> "10000000")).isLeft)
