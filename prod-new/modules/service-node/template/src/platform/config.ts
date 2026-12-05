// Configuration: the ONLY module that reads the process environment (tests/architecture
// fails if any other source file touches process.env). Parsed once into a frozen object.
import { z } from "zod";

export const MIN_TOKEN_LENGTH = 32;

export interface Config {
  readonly host: string;
  readonly port: number;
  readonly apiToken: string;
  readonly revision: string;
  readonly logLevel: "debug" | "info" | "warn" | "error";
  readonly shutdownDrainMs: number;
  readonly shutdownTimeoutMs: number;
}

/** The environment does not describe a runnable service; the message lists every problem. */
export class ConfigError extends Error {
  override name = "ConfigError";
}

const digits = (max: number) =>
  z
    .string()
    .regex(/^[0-9]{1,9}$/)
    .transform(Number)
    .pipe(z.number().int().min(0).max(max));

const schema = z.strictObject({
  SVC_HOST: z.string().min(1).default("127.0.0.1"),
  SVC_PORT: digits(65535).default(8080),
  SVC_API_TOKEN: z
    .string()
    .regex(new RegExp(`^[A-Za-z0-9._~+/=-]{${String(MIN_TOKEN_LENGTH)},256}$`), {
      error: `required: at least ${String(MIN_TOKEN_LENGTH)} URL-safe characters`,
    }),
  SVC_REVISION: z.string().min(1).max(64).default("unknown"),
  SVC_LOG_LEVEL: z.enum(["debug", "info", "warn", "error"]).default("info"),
  SHUTDOWN_DRAIN_MS: digits(60_000).default(0),
  SHUTDOWN_TIMEOUT_MS: digits(120_000).default(10_000),
});

const KEYS = Object.keys(schema.shape);

export function load(environ: Readonly<Record<string, string | undefined>> = process.env): Config {
  const picked: Record<string, string> = {};
  for (const key of KEYS) {
    const value = environ[key];
    if (value !== undefined) {
      picked[key] = value;
    }
  }
  const parsed = schema.safeParse(picked);
  if (!parsed.success) {
    // names the variables only: a rejected value (a token) never reaches the message
    const names = parsed.error.issues.map((i) => `${String(i.path[0])}: ${i.message}`);
    throw new ConfigError(`invalid configuration: ${names.join("; ")}`);
  }
  const v = parsed.data;
  return Object.freeze({
    host: v.SVC_HOST,
    port: v.SVC_PORT,
    apiToken: v.SVC_API_TOKEN,
    revision: v.SVC_REVISION,
    logLevel: v.SVC_LOG_LEVEL,
    shutdownDrainMs: v.SHUTDOWN_DRAIN_MS,
    shutdownTimeoutMs: v.SHUTDOWN_TIMEOUT_MS,
  });
}
