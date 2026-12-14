// Dependency-audit waivers. One per line: `<advisory id> <expiry YYYY-MM-DD> <owner> <reason>`.
// A waiver is honoured until its expiry (inclusive) and is a failure after it, so it can never become
// permanent by neglect. Malformed lines, duplicate ids, a missing owner or reason and an expiry more
// than 180 days ahead are failures too. CLI: prints the osv-scanner ignore config (TOML) for a valid
// file, else the problems on stderr and exit 1. Run by gates/audit.sh through the pinned Node image.
import { readFileSync } from "node:fs";

export const MAX_DAYS_AHEAD = 180;
const ID = /^(OSV|GHSA|CVE|GO|PYSEC|RUSTSEC)-[A-Za-z0-9-]+$/;
const DAY = /^(\d{4})-(\d{2})-(\d{2})$/;
const OWNER = /^[a-z0-9][a-z0-9_.-]*$/;

export interface Waiver {
  readonly id: string;
  readonly expiry: string;
  readonly owner: string;
  readonly reason: string;
}

export function parseWaivers(text: string, today: Date): { waivers: Waiver[]; problems: string[] } {
  const waivers: Waiver[] = [];
  const problems: string[] = [];
  const seen = new Set<string>();
  const todayDay = today.toISOString().slice(0, 10);
  const limit = new Date(today.getTime() + MAX_DAYS_AHEAD * 86_400_000).toISOString().slice(0, 10);
  text.split("\n").forEach((raw, index) => {
    const line = raw.trim();
    if (line === "" || line.startsWith("#")) return;
    const at = `line ${String(index + 1)}`;
    const [id = "", expiry = "", owner = "", ...rest] = line.split(/\s+/);
    const reason = rest.join(" ");
    const day = DAY.exec(expiry);
    const real =
      day !== null && new Date(`${expiry}T00:00:00Z`).toISOString().slice(0, 10) === expiry;
    if (!ID.test(id) || !real || !OWNER.test(owner) || reason === "") {
      problems.push(
        `${at}: expected "<id> <YYYY-MM-DD> <owner> <reason>" (id, date, owner and reason all required)`,
      );
      return;
    }
    if (seen.has(id)) problems.push(`${at}: duplicate waiver for ${id}`);
    seen.add(id);
    if (expiry < todayDay) problems.push(`${at}: waiver for ${id} expired on ${expiry}`);
    else if (expiry > limit)
      problems.push(
        `${at}: waiver for ${id} expires more than ${String(MAX_DAYS_AHEAD)} days ahead`,
      );
    waivers.push({ id, expiry, owner, reason });
  });
  return { waivers, problems };
}

export function toOsvConfig(waivers: readonly Waiver[]): string {
  return waivers
    .map((w) => {
      const reason = `${w.reason} (owner ${w.owner})`.replaceAll('"', "'");
      return `[[IgnoredVulns]]\nid = "${w.id}"\nignoreUntil = ${w.expiry}\nreason = "${reason}"\n`;
    })
    .join("\n");
}

// The CLI's "today", read ONCE. FAKE_NOW (an ISO instant) moves it so a forward-clock run can prove a dated waiver
// still behaves a year on; it can only move it FORWARD: an instant before the real clock would revive an expired
// waiver, so it is refused rather than honoured (the gate must not be weakenable by an env).
export function resolveNow(env: Record<string, string | undefined>, real: Date = new Date()): Date {
  const raw = env.FAKE_NOW;
  if (raw === undefined || raw === "") return real;
  const fake = new Date(raw);
  if (Number.isNaN(fake.getTime())) throw new Error(`FAKE_NOW is not a date: ${raw}`);
  if (fake.getTime() < real.getTime()) throw new Error(`FAKE_NOW ${raw} is before the real clock: it may only move the clock forward`);
  return fake;
}

if (import.meta.main) {
  const file = process.argv[2] ?? "";
  let now: Date;
  try {
    now = resolveNow(process.env);
  } catch (e) {
    process.stderr.write(`${(e as Error).message}\n`);
    process.exit(1);
  }
  const { waivers, problems } = parseWaivers(readFileSync(file, "utf8"), now);
  if (problems.length > 0) {
    process.stderr.write(`audit waivers refused:\n${problems.map((p) => `  ${p}`).join("\n")}\n`);
    process.exit(1);
  }
  process.stdout.write(toOsvConfig(waivers));
}
