package service.shell

import java.security.SecureRandom

/** W3C trace context (the `traceparent` header). An incoming valid header is continued: same trace id, a fresh span id
  * whose parent is the caller's span. A missing or malformed header starts a new trace. Nothing is exported from here:
  * the ids ride on spans, in logs and in the response header.
  */
final case class TraceContext(traceId: String, spanId: String, parentId: Option[String], flags: String):
  def header: String = s"00-$traceId-$spanId-$flags"

  /** A child span of this context: same trace, this span becomes the parent. */
  def child(): TraceContext = TraceContext(traceId, Trace.randomHex(8), Some(spanId), flags)

object Trace:
  private val Pattern = "00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})".r
  private val random = SecureRandom()

  def fromHeader(header: Option[String]): TraceContext =
    header match
      case Some(Pattern(trace, parent, flags)) if !allZero(trace.nn) && !allZero(parent.nn) =>
        TraceContext(trace.nn, randomHex(8), Some(parent.nn), flags.nn)
      case _ => fresh()

  def fresh(): TraceContext = TraceContext(randomHex(16), randomHex(8), None, "01")

  private def allZero(hex: String): Boolean = hex.forall(_ == '0')

  private[shell] def randomHex(bytes: Int): String =
    val raw = new Array[Byte](bytes)
    random.nextBytes(raw)
    raw.map(b => f"${b & 0xff}%02x").mkString
