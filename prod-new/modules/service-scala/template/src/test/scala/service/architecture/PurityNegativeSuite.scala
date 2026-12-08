package service.architecture

import scala.jdk.CollectionConverters.*

/** Every rule of CorePurity must be able to FAIL: one planted fixture per violation family (src/test/scala/service/
  * archfixtures/<family>/Bad.scala) is judged by the same engine and must be refused for the named reason; the `clean`
  * fixture is the green control that proves the engine does not refuse everything.
  */
class PurityNegativeSuite extends munit.FunSuite:
  private val families: List[(String, String)] = List(
    "clock" -> "java.lang.System",
    "nanotime" -> "java.lang.System",
    "instant" -> "java.time.",
    "javarandom" -> "java.util.Random",
    "scalarandom" -> "scala.util.Random",
    "uuid" -> "java.util.UUID",
    "thread" -> "java.lang.Thread",
    "javaio" -> "java.io.File",
    "nio" -> "java.nio.",
    "sysenv" -> "scala.sys.",
    "getenv" -> "java.lang.System",
    "println" -> "scala.Predef.println",
    "exit" -> "java.lang.System",
    "objectvar" -> "is not final",
    "classvar" -> "is not final",
    "lazyval" -> "is not final",
    "nullconst" -> "uses the null constant",
    "throwing" -> "constructs java.lang.IllegalStateException",
    "requires" -> "scala.Predef.require",
    "atomic" -> "java.util.concurrent.",
    "mutable" -> "scala.collection.mutable.",
    "future" -> "scala.concurrent.",
    "source" -> "scala.io.",
    "process" -> "java.lang.ProcessBuilder",
    "reflect" -> "java.lang.Class.forName",
    "monitor" -> "uses a monitor",
    "shell" -> "service.shell.",
    "orchestration" -> "service.orchestration."
  )

  test("the clean fixture is green so the engine does not refuse everything"):
    val classes = CorePurity.importFixtures("clean")
    assert(classes.asScala.nonEmpty, "the clean fixture was not found")
    assertEquals(CorePurity.violations(classes), Nil)

  test("every planted violation family is caught for its own reason"):
    val missed = families.flatMap: (family, token) =>
      val classes = CorePurity.importFixtures(family)
      val found = CorePurity.violations(classes)
      if classes.asScala.isEmpty then Some(s"$family: fixture not found")
      else if !found.exists(_.contains(token)) then Some(s"$family: no violation mentions $token (got $found)")
      else None
    assertEquals(missed, Nil)

  test("every fixture directory has a family in the table"):
    val all = CorePurity
      .importFixtures("")
      .asScala
      .map(_.getPackageName)
      .filter(_.startsWith("service.archfixtures."))
      .map(_.stripPrefix("service.archfixtures.").takeWhile(_ != '.'))
      .toSet
    assertEquals(all, families.map(_._1).toSet + "clean")
