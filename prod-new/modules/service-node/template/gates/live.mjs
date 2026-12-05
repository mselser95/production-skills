// A real process, a real socket: start `node src/main.ts`, check /healthz, /readyz, a deposit and
// /metrics, then SIGTERM it and check the graceful shutdown (readyz 503 during the drain, exit 0,
// the log line). Runs inside the pinned Node image: `make live`.
import { spawn } from "node:child_process";
import { join } from "node:path";

const root = join(import.meta.dirname, "..");
const port = 18080;
const token = "live-test-token-".padEnd(40, "x");
const base = `http://127.0.0.1:${String(port)}`;
const child = spawn(process.execPath, ["src/main.ts"], {
  cwd: root,
  env: {
    PATH: process.env.PATH,
    SVC_PORT: String(port),
    SVC_API_TOKEN: token,
    SVC_REVISION: "live",
    SHUTDOWN_DRAIN_MS: "1500",
  },
  stdio: ["ignore", "pipe", "pipe"],
});
let log = "";
child.stdout.on("data", (d) => (log += d));
child.stderr.on("data", (d) => (log += d));
const exited = new Promise((resolve) =>
  child.on("exit", (code, signal) => resolve({ code, signal })),
);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const check = (ok, what) => {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  if (!ok) {
    child.kill("SIGKILL");
    console.log(log);
    process.exit(1);
  }
};

for (let i = 0; i < 50 && !log.includes("listening"); i += 1) await sleep(100);
check(log.includes('"revision":"live"'), "starts and logs listening with the revision");
check((await fetch(`${base}/healthz`)).status === 200, "/healthz 200");
check((await fetch(`${base}/readyz`)).status === 200, "/readyz 200");
const dep = await fetch(`${base}/v1/deposits`, {
  method: "POST",
  headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
  body: '{"amount":"12.34"}',
});
check(dep.status === 200, "POST /v1/deposits 200");
const metrics = await (await fetch(`${base}/metrics`)).text();
check(
  metrics.includes('svc_build_info{revision="live"} 1') &&
    metrics.includes("svc_ledger_balance_minor 1234"),
  "/metrics shows build info and the balance",
);
check(!log.includes(token), "the token is never logged");

child.kill("SIGTERM");
await sleep(400);
check((await fetch(`${base}/readyz`)).status === 503, "/readyz is 503 while draining");
check((await fetch(`${base}/healthz`)).status === 200, "/healthz stays 200 while draining");
const result = await exited;
check(result.code === 0, `exits 0 after SIGTERM (got ${JSON.stringify(result)})`);
check(log.includes("shutdown started"), "logs the shutdown");
console.log("live: ok");
