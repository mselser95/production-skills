package service.shell;

import java.io.PrintStream;
import java.time.Instant;
import java.util.Map;
import java.util.TreeMap;

/**
 * Structured logs: one JSON object per line on stdout, with the active trace id when there is one.
 */
public final class Logs {
  private final PrintStream out;

  public Logs(PrintStream out) {
    this.out = out;
  }

  public void info(String msg, Map<String, String> fields) {
    write("info", msg, fields);
  }

  public void error(String msg, Map<String, String> fields) {
    write("error", msg, fields);
  }

  private void write(String level, String msg, Map<String, String> fields) {
    Map<String, String> all = new TreeMap<>(fields);
    all.put("level", level);
    all.put("msg", msg);
    all.put("ts", Instant.now().toString());
    StringBuilder sb = new StringBuilder("{");
    boolean first = true;
    for (Map.Entry<String, String> e : all.entrySet()) {
      if (!first) {
        sb.append(',');
      }
      first = false;
      sb.append('"')
          .append(escape(e.getKey()))
          .append("\":\"")
          .append(escape(e.getValue()))
          .append('"');
    }
    out.println(sb.append('}'));
  }

  static String escape(String s) {
    StringBuilder b = new StringBuilder();
    for (int i = 0; i < s.length(); i++) {
      char c = s.charAt(i);
      if (c == '"' || c == '\\') {
        b.append('\\').append(c);
      } else if (c < 0x20) {
        b.append(String.format("\\u%04x", (int) c));
      } else {
        b.append(c);
      }
    }
    return b.toString();
  }
}
