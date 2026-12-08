package service.architecture

import com.tngtech.archunit.core.domain.{JavaClass, JavaClasses, JavaModifier}
import com.tngtech.archunit.core.importer.{ClassFileImporter, ImportOption}
import java.nio.file.{Files, Path}
import scala.jdk.CollectionConverters.*

/** The purity rules of the core zone, as an ALLOWLIST over bytecode: every type a core class depends on, every call it
  * makes and every field it declares is judged from the class file, never from the source text. The same engine judges
  * the real core (no violation allowed) and each planted fixture (a violation required): see PurityNegativeSuite.
  */
object CorePurity:

  /** The types a pure core may mention outside its own package: the JVM's value types and the Scala library's immutable
    * data, pattern matching and enum machinery. Nothing that reads a clock, an environment, a file, a thread, an
    * entropy source or a mutable collection is on this list; a name that is not listed is a violation.
    */
  val AllowedTypes: Set[String] = Set(
    "java.lang.Object",
    "java.lang.String",
    "java.lang.Long",
    "java.lang.Integer",
    "java.lang.Boolean",
    "java.lang.Character",
    "java.lang.Math",
    "java.lang.Enum",
    "java.lang.Comparable",
    "java.lang.CharSequence",
    "java.lang.Class",
    "java.lang.Void",
    "java.lang.Number",
    "java.lang.StringBuilder",
    "java.io.Serializable",
    "java.lang.Deprecated",
    "java.lang.annotation.Annotation",
    "java.lang.invoke.SerializedLambda",
    "java.util.Objects",
    "java.lang.Throwable",
    "java.lang.IndexOutOfBoundsException",
    "java.lang.IllegalArgumentException",
    "java.util.NoSuchElementException",
    "scala.Option",
    "scala.Some",
    "scala.None$",
    "scala.util.Either",
    "scala.util.Left",
    "scala.util.Right",
    "scala.util.Left$",
    "scala.util.Right$",
    "scala.Product",
    "scala.Equals",
    "scala.Serializable",
    "scala.CanEqual",
    "scala.CanEqual$",
    "scala.MatchError",
    "scala.Tuple2",
    "scala.Function0",
    "scala.Function1",
    "scala.Function2",
    "scala.Predef$",
    "scala.Unit$",
    "scala.runtime.Statics",
    "scala.runtime.ScalaRunTime$",
    "scala.runtime.Scala3RunTime$",
    "scala.runtime.Enum",
    "scala.runtime.EnumValue",
    "scala.runtime.EnumValues",
    "scala.runtime.ModuleSerializationProxy",
    "scala.runtime.BoxesRunTime",
    "scala.deriving.Mirror",
    "scala.deriving.Mirror$Product",
    "scala.deriving.Mirror$Singleton",
    "scala.deriving.Mirror$Sum",
    "scala.collection.immutable.Vector",
    "scala.collection.immutable.List",
    "scala.collection.immutable.Seq",
    "scala.collection.immutable.Map",
    "scala.collection.immutable.Set",
    "scala.collection.StringOps$",
    "scala.collection.Iterator",
    "scala.collection.IterableOnce",
    "scala.collection.immutable.Nil$",
    "scala.package$",
    "scala.runtime.LambdaDeserialize",
    "scala.annotation.Annotation",
    "scala.annotation.internal.SourceFile",
    "scala.annotation.internal.Child",
    "scala.runtime.Nothing$",
    "scala.runtime.Null$",
    "scala.reflect.ClassTag",
    "scala.reflect.Enum",
    "scala.CanEqual$derived$"
  )

  /** Methods of `scala.Predef$` the core may call (implicit conversions of strings and identity). Everything else on
    * Predef, `println` and `require` first of all, is refused.
    */
  val AllowedPredef: Set[String] = Set("augmentString", "wrapString", "identity", "$conforms", "genericWrapArray")

  /** Methods the compiler generates for every enum and case class: only these may construct a Throwable (an enum's
    * `valueOf`, a case class's `productElement`). A `throw` anywhere else is a domain error that is not a value.
    */
  val GeneratedThrowers: Set[String] = Set("valueOf", "fromOrdinal", "productElement", "productElementName", "ordinal")

  private val ForbiddenFamilies: List[String] =
    List(
      "java.lang.System",
      "java.lang.Runtime",
      "java.lang.Thread",
      "java.util.Random",
      "scala.util.Random",
      "java.time.",
      "java.io.",
      "java.nio.",
      "java.net.",
      "scala.sys.",
      "scala.io.",
      "scala.Console",
      "scala.concurrent.",
      "java.util.concurrent.",
      "java.lang.reflect.",
      "java.lang.invoke.",
      "java.util.UUID",
      "java.security.",
      "scala.collection.mutable.",
      "service.shell.",
      "service.orchestration."
    )

  /** The compiled MAIN classes of one or more packages (test classes and jars are not imported). */
  def importPackages(packages: String*): JavaClasses =
    ClassFileImporter()
      .withImportOption(ImportOption.DoNotIncludeJars())
      .withImportOption(ImportOption.DoNotIncludeTests())
      .importPackages(packages*)

  /** The compiled TEST classes of the planted-violation fixtures: the only place a fixture is imported from. */
  def importFixtures(family: String): JavaClasses =
    ClassFileImporter()
      .withImportOption(ImportOption.DoNotIncludeJars())
      .importPackages("service.archfixtures." + family)

  /** Every violation of the core rules in `classes`; empty means pure. */
  def violations(classes: JavaClasses): List[String] =
    classes.asScala.toList.flatMap(violationsOf)

  private def violationsOf(c: JavaClass): List[String] =
    val own = c.getPackageName
    val types = c.getDirectDependenciesFromSelf.asScala.toList
      .map(d => elementOf(d.getTargetClass.getFullName))
      .distinct
      .collect:
        case t if !t.startsWith(own) && !AllowedTypes.contains(t) =>
          val why = ForbiddenFamilies.find(t.startsWith).fold("not on the allowlist")(p => s"forbidden family $p")
          s"${c.getName}: depends on $t ($why)"
    val predef = c.getMethodCallsFromSelf.asScala.toList.collect:
      case m if m.getTargetOwner.getFullName == "scala.Predef$" && !AllowedPredef.contains(m.getName) =>
        s"${c.getName}: calls scala.Predef.${m.getName} (not on the Predef allowlist)"
    val reflection = c.getMethodCallsFromSelf.asScala.toList.collect:
      case m if m.getTargetOwner.getFullName == "java.lang.Class" =>
        s"${c.getName}: calls java.lang.Class.${m.getName} (reflection)"
    val throwers = c.getConstructorCallsFromSelf.asScala.toList.collect:
      case k
          if k.getTargetOwner.isAssignableTo(classOf[Throwable]) &&
            k.getTargetOwner.getFullName != "scala.MatchError" && !GeneratedThrowers.contains(k.getOrigin.getName) =>
        s"${c.getName}.${k.getOrigin.getName}: constructs ${k.getTargetOwner.getFullName} (a domain error is a value of an ADT, not an exception)"
    val fields = c.getFields.asScala.toList.collect:
      case f if !f.getModifiers.contains(JavaModifier.FINAL) =>
        s"${c.getName}: field ${f.getName} is not final (a var, a lazy val or a volatile: mutable state)"
    (types ++ predef ++ reflection ++ throwers ++ fields ++ scanCode(c)).distinct

  /** `[Lpkg.Name;` and `pkg.Name[]` are judged by their element type. */
  private def elementOf(name: String): String =
    if name.startsWith("[L") && name.endsWith(";") then name.substring(2, name.length - 1)
    else if name.endsWith("[]") then name.dropRight(2)
    else name

  /** The opcodes a pure core never uses: a null constant, a monitor (synchronized). Read by the Java helper. */
  private def scanCode(c: JavaClass): List[String] =
    c.getSource
      .map(_.getUri)
      .map(uri => Opcodes.forbidden(Files.readAllBytes(Path.of(uri)), c.getName).asScala.toList)
      .orElse(Nil)
