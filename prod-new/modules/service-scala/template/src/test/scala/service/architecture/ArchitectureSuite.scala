package service.architecture

import scala.jdk.CollectionConverters.*

class ArchitectureSuite extends munit.FunSuite:
  private val core = CorePurity.importPackages("service.core")
  private val orchestration = CorePurity.importPackages("service.orchestration")
  private val shell = CorePurity.importPackages("service.shell")

  test("the core zone is not empty"):
    assert(core.asScala.exists(_.getSimpleName == "Ledger"))

  test("core imports nothing from orchestration or the shell"):
    val bad = core.asScala
      .flatMap(_.getDirectDependenciesFromSelf.asScala)
      .map(_.getTargetClass.getFullName)
      .filter(t => t.startsWith("service.shell") || t.startsWith("service.orchestration"))
    assertEquals(bad.toList, Nil)

  test("the core uses only the value types and the immutable Scala basics"):
    assertEquals(CorePurity.violations(core), Nil)

  test("orchestration uses no vendor client and does not import the shell"):
    val banned = List("service.shell", "com.sun.", "java.net.", "java.io.", "java.nio.", "scala.io.", "scala.sys.")
    val bad = orchestration.asScala
      .flatMap(_.getDirectDependenciesFromSelf.asScala)
      .map(_.getTargetClass.getFullName)
      .filter(t => t != "java.io.Serializable" && banned.exists(t.startsWith))
    assertEquals(bad.toList, Nil)

  test("only Config reads the environment"):
    val readers = (core.asScala ++ orchestration.asScala ++ shell.asScala).flatMap: c =>
      c.getMethodCallsFromSelf.asScala.collect:
        case m
            if m.getTargetOwner.getFullName == "java.lang.System" && Set("getenv", "getProperty", "getProperties")
              .contains(m.getName) =>
          c.getName
        case m
            if m.getTargetOwner.getFullName
              .startsWith("scala.sys.package") && Set("env", "props").contains(m.getName) =>
          c.getName
    assertEquals(readers.filterNot(_.startsWith("service.shell.Config")).toList, Nil)
    assert(
      readers.exists(_.startsWith("service.shell.Config")),
      "the one reader must exist, or this rule watches nothing"
    )

  test("every main class lives in one of the three zones"):
    val all = CorePurity
      .importPackages("service")
      .asScala
      .map(_.getName)
      .filter(n => !n.startsWith("service.architecture") && !n.startsWith("service.archfixtures"))
    val outside = all
      .filterNot(n =>
        n.startsWith("service.core.") || n.startsWith("service.orchestration.") || n.startsWith("service.shell.")
      )
      .filterNot(n => n.endsWith("Suite") || n.contains("Suite$") || n.contains("LedgerProperties"))
    assertEquals(outside.toList, Nil)
