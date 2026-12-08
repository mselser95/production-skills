package service.shell

import java.io.PrintStream
import java.time.Instant
import java.util.TreeMap

/** Structured logs: one JSON object per line on stdout. */
class Logs(
    private val out: PrintStream,
) {
    fun info(
        msg: String,
        fields: Map<String, String>,
    ) = write("info", msg, fields)

    fun error(
        msg: String,
        fields: Map<String, String>,
    ) = write("error", msg, fields)

    private fun write(
        level: String,
        msg: String,
        fields: Map<String, String>,
    ) {
        val all = TreeMap(fields)
        all["level"] = level
        all["msg"] = msg
        all["ts"] = Instant.now().toString()
        val sb = StringBuilder("{")
        var first = true
        for ((k, v) in all) {
            if (!first) {
                sb.append(',')
            }
            first = false
            sb
                .append('"')
                .append(escape(k))
                .append("\":\"")
                .append(escape(v))
                .append('"')
        }
        out.println(sb.append('}'))
    }

    companion object {
        internal fun escape(s: String): String {
            val b = StringBuilder()
            for (c in s) {
                when {
                    c == '"' || c == '\\' -> b.append('\\').append(c)
                    c.code < 0x20 -> b.append("\\u").append(c.code.toString(16).padStart(4, '0'))
                    else -> b.append(c)
                }
            }
            return b.toString()
        }
    }
}
