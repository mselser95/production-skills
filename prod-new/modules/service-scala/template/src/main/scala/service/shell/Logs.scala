package service.shell

import java.io.PrintStream
import java.time.Instant
import scala.collection.immutable.TreeMap

/** Structured logs: one JSON object per line. */
final class Logs(out: PrintStream):
  def info(msg: String, fields: Map[String, String]): Unit = write("info", msg, fields)

  def error(msg: String, fields: Map[String, String]): Unit = write("error", msg, fields)

  private def write(level: String, msg: String, fields: Map[String, String]): Unit =
    val all = TreeMap.from(fields) ++ Seq("level" -> level, "msg" -> msg, "ts" -> Instant.now().toString)
    val body = all.iterator.map((k, v) => "\"" + Logs.escape(k) + "\":\"" + Logs.escape(v) + "\"").mkString(",")
    out.println("{" + body + "}")

object Logs:
  private[shell] def escape(s: String): String =
    val b = StringBuilder()
    s.foreach: c =>
      if c == '"' || c == '\\' then b.append('\\').append(c)
      else if c < 0x20 then b.append("\\u").append(f"${c.toInt}%04x")
      else b.append(c)
    b.toString
