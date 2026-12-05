// JSON logs to stdout through pino. Secrets are redacted by path; control characters are escaped
// by the JSON encoding. The logger is injected into the composition root, never imported by
// domain, app or adapters.
import { pino, type Logger } from "pino";

export function createLogger(level: string): Logger {
  return pino({
    level,
    base: null,
    redact: {
      paths: ["authorization", "cookie", "*.authorization", "*.cookie", "*.token", "*.password"],
      censor: "[redacted]",
    },
  });
}
