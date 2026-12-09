#!/usr/bin/env bun
/**
 * Manual local integration harness for testing Feedback -> ProcrastiMate direct App Group handoff
 * on one iOS Simulator (NOT run in CI or git hooks).
 *
 * Starts a scratch ProcrastiMate server on port 6122 behind a local fault-injecting TCP/HTTP proxy
 * on port 6121 (ProcrastiMate Debug's API_URL) with a control endpoint on port 6123, builds and
 * installs ProcrastiMate Debug and `examples/todo-ios --procrastimate` on the same simulator, and
 * verifies both apps share the exact same `group.com.stefan.shared` container directory.
 *
 * Usage:
 *   ./scripts/test-procrastimate-local.ts [options]
 *
 * Options:
 *   --udid <id>                 Target simulator UDID (defaults to `agent-simulator udid` or booted sim)
 *   --procrastimate-dir <path>  Local ProcrastiMate checkout (default: ~/code/procrastimate)
 *   --project <name>            Feedback.procrastimateProject (default: Feedback)
 *   --section <name>            Feedback.procrastimateSection (default: Todo)
 *   --proxy-port <n>            Proxy port ProcrastiMate Debug talks to (default: 6121)
 *   --server-port <n>           Scratch ProcrastiMate server port (default: 6122)
 *   --control-port <n>          Fault proxy control HTTP port (default: 6123)
 *   --reset                     Delete the simulator's shared `procrastimate-feedback/` folder first
 *   --no-build                  Skip building/installing apps (just start scratch server + fault proxy)
 *   --proxy-only                Start only the scratch server + fault proxy (no simulator commands)
 *   --help, -h                  Show usage
 */
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { createConnection, createServer, type Socket } from "node:net";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";

type FaultMode = "pass" | "offline" | "blackhole" | "drop" | "slow";

interface LogEntry {
  at: string;
  mode: FaultMode;
  requestLine: string;
}

const repoRoot = resolve(import.meta.dir, "..");
const { values } = parseArgs({
  options: {
    udid: { type: "string" },
    "procrastimate-dir": { type: "string", default: join(homedir(), "code/procrastimate") },
    project: { type: "string", default: "Feedback" },
    section: { type: "string", default: "Todo" },
    "proxy-port": { type: "string", default: "6121" },
    "server-port": { type: "string", default: "6122" },
    "control-port": { type: "string", default: "6123" },
    reset: { type: "boolean", default: false },
    "no-build": { type: "boolean", default: false },
    "proxy-only": { type: "boolean", default: false },
    help: { type: "boolean", short: "h", default: false },
  },
});

if (values.help) {
  console.log(`Usage: ./scripts/test-procrastimate-local.ts [--udid <id>] [--procrastimate-dir <path>] [--project Feedback] [--section Todo] [--proxy-port 6121] [--server-port 6122] [--control-port 6123] [--reset] [--no-build] [--proxy-only]

Fault proxy control API (http://127.0.0.1:<control-port>):
  GET  /status       Current mode, delayMs, and logged HTTP request lines
  POST /mode         JSON {"mode":"pass"|"offline"|"blackhole"|"drop"|"slow","delayMs":2000}
  POST /reset-log    Clear logged requests (assert zero requests during offline flows)`);
  process.exit(0);
}

const proxyPort = Number(values["proxy-port"]);
const serverPort = Number(values["server-port"]);
const controlPort = Number(values["control-port"]);
const procrastimateDir = resolve(values["procrastimate-dir"]!);

if (!existsSync(join(procrastimateDir, "server/src/index.ts"))) {
  throw new Error(`No ProcrastiMate checkout at ${procrastimateDir}. Pass --procrastimate-dir <path>.`);
}

async function run(args: string[], cwd: string, env?: Record<string, string>, inherit = false): Promise<string> {
  const proc = Bun.spawn(args, {
    cwd,
    env: env ? { ...process.env, ...env } : undefined,
    stdin: "ignore",
    stdout: inherit ? "inherit" : "pipe",
    stderr: inherit ? "inherit" : "pipe",
  });
  const [code, stdout, stderr] = await Promise.all([
    proc.exited,
    inherit ? "" : new Response(proc.stdout).text(),
    inherit ? "" : new Response(proc.stderr).text(),
  ]);
  if (code !== 0) {
    throw new Error(`${args.join(" ")} failed (${code}).${stderr ? `\n${stderr}` : ""}`);
  }
  return stdout;
}

async function resolveUDID(): Promise<string> {
  if (values.udid) return values.udid;
  const agentSim = join(homedir(), "bin/agent-simulator");
  if (existsSync(agentSim)) {
    return (await run([agentSim, "udid"], repoRoot)).trim();
  }
  const raw = JSON.parse(await run(["xcrun", "simctl", "list", "devices", "booted", "--json"], repoRoot)) as {
    devices: Record<string, Array<{ udid: string }>>;
  };
  const booted = Object.values(raw.devices).flat()[0]?.udid;
  if (!booted) throw new Error("No booted simulator found. Pass --udid <id> or boot a simulator first.");
  return booted;
}

async function appGroupContainer(udid: string, bundleId: string, group: string): Promise<string> {
  const output = await run(["xcrun", "simctl", "get_app_container", udid, bundleId, "groups"], repoRoot);
  for (const line of output.split(/\r?\n/)) {
    const match = line.match(/^(\S+)\s+(.+)$/);
    if (match?.[1] === group) return match[2]!.trim();
  }
  throw new Error(`${bundleId} on simulator ${udid} does not expose App Group ${group}.\nOutput:\n${output}`);
}

async function findBuiltApp(productsDir: string): Promise<{ appPath: string; executablePath: string; bundleId: string }> {
  const apps = readdirSync(productsDir).filter((file) => file.endsWith(".app"));
  if (apps.length !== 1) {
    throw new Error(`Expected one .app in ${productsDir}; found ${apps.length}.`);
  }
  const appPath = join(productsDir, apps[0]!);
  const plist = join(appPath, "Info.plist");
  const executable = (await run(["plutil", "-extract", "CFBundleExecutable", "raw", plist], repoRoot)).trim();
  const bundleId = (await run(["plutil", "-extract", "CFBundleIdentifier", "raw", plist], repoRoot)).trim();
  return { appPath, executablePath: join(appPath, executable), bundleId };
}

async function assertEmbeddedGroup(binaryPath: string, group: string): Promise<void> {
  const output = await run(["strings", binaryPath], repoRoot);
  if (!output.includes(group)) {
    throw new Error(`Built binary ${binaryPath} does not contain entitlement ${group}.`);
  }
}

function startFaultProxy(dbFile: string) {
  let mode: FaultMode = "pass";
  let delayMs = 2000;
  const log: LogEntry[] = [];
  const activeSockets = new Set<Socket>();

  const recordRequestLines = (chunk: string | Buffer) => {
    const text = typeof chunk === "string" ? chunk : chunk.toString("latin1");
    const lines = text.split("\r\n");
    for (const line of lines) {
      if (/^(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+\S+\s+HTTP\/1\.[01]$/.test(line)) {
        log.push({ at: new Date().toISOString(), mode, requestLine: line });
      }
    }
  };

  const tcpProxy = createServer((client) => {
    activeSockets.add(client);
    client.on("close", () => activeSockets.delete(client));

    if (mode === "offline") {
      client.destroy();
      return;
    }

    if (mode === "blackhole") {
      client.on("data", recordRequestLines);
      return;
    }

    const connectUpstream = () => {
      const upstream = createConnection({ host: "127.0.0.1", port: serverPort });
      activeSockets.add(upstream);
      upstream.on("close", () => activeSockets.delete(upstream));
      upstream.on("error", () => client.destroy());
      client.on("error", () => upstream.destroy());

      if (mode === "drop") {
        client.once("data", (chunk) => {
          recordRequestLines(chunk);
          upstream.write(chunk);
          setTimeout(() => {
            upstream.destroy();
            client.destroy();
          }, 50);
        });
        return;
      }

      client.on("data", (chunk) => {
        recordRequestLines(chunk);
        upstream.write(chunk);
      });
      upstream.on("data", (chunk) => client.write(chunk));
      client.on("end", () => upstream.end());
      upstream.on("end", () => client.end());
    };

    if (mode === "slow") {
      const buffered: Array<string | Buffer> = [];
      const onData = (chunk: string | Buffer) => {
        recordRequestLines(chunk);
        buffered.push(chunk);
      };
      client.on("data", onData);
      setTimeout(() => {
        if (client.destroyed) return;
        client.off("data", onData);
        const upstream = createConnection({ host: "127.0.0.1", port: serverPort });
        activeSockets.add(upstream);
        upstream.on("close", () => activeSockets.delete(upstream));
        upstream.on("error", () => client.destroy());
        client.on("error", () => upstream.destroy());
        for (const chunk of buffered) upstream.write(chunk);
        client.on("data", (chunk) => {
          recordRequestLines(chunk);
          upstream.write(chunk);
        });
        upstream.on("data", (chunk) => client.write(chunk));
        client.on("end", () => upstream.end());
        upstream.on("end", () => client.end());
      }, delayMs);
    } else {
      connectUpstream();
    }
  });

  tcpProxy.listen(proxyPort, "127.0.0.1");

  const control = Bun.serve({
    hostname: "127.0.0.1",
    port: controlPort,
    async fetch(request) {
      const url = new URL(request.url);
      if (request.method === "GET" && url.pathname === "/status") {
        return Response.json({ mode, delayMs, dbFile, count: log.length, log });
      }
      if (request.method === "POST" && url.pathname === "/reset-log") {
        log.length = 0;
        return Response.json({ ok: true });
      }
      if (request.method === "POST" && url.pathname === "/mode") {
        const body = (await request.json()) as { mode?: FaultMode; delayMs?: number };
        if (body.mode && ["pass", "offline", "blackhole", "drop", "slow"].includes(body.mode)) {
          mode = body.mode;
          if (mode === "offline" || mode === "blackhole") {
            for (const socket of activeSockets) socket.destroy();
          }
        }
        if (typeof body.delayMs === "number" && body.delayMs >= 0) {
          delayMs = body.delayMs;
        }
        return Response.json({ mode, delayMs });
      }
      return new Response("Not found", { status: 404 });
    },
  });

  return {
    stop() {
      for (const socket of activeSockets) socket.destroy();
      tcpProxy.close();
      control.stop(true);
    },
  };
}

async function waitForServer(port: number) {
  for (let i = 0; i < 60; i++) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/api/auth/methods`, { signal: AbortSignal.timeout(1000) });
      if (res.ok) return;
    } catch {}
    await Bun.sleep(250);
  }
  throw new Error(`Scratch ProcrastiMate server did not answer on 127.0.0.1:${port} within 15s.`);
}

async function main() {
  const scratchDir = mkdtempSync(join(tmpdir(), "procrastimate-feedback-local-"));
  const dbFile = join(scratchDir, "test.sqlite");
  console.log(`Scratch DB: ${dbFile}`);

  const server = Bun.spawn(["bun", "src/index.ts"], {
    cwd: join(procrastimateDir, "server"),
    env: {
      ...process.env,
      PROCRASTIMATE_DATABASE: dbFile,
      API_PORT: String(serverPort),
    },
    stdin: "ignore",
    stdout: "inherit",
    stderr: "inherit",
  });

  const proxy = startFaultProxy(dbFile);
  const cleanup = () => {
    proxy.stop();
    server.kill("SIGTERM");
    rmSync(scratchDir, { recursive: true, force: true });
  };
  for (const signal of ["SIGINT", "SIGTERM"] as const) {
    process.on(signal, () => {
      cleanup();
      process.exit(0);
    });
  }

  try {
    await waitForServer(serverPort);
    console.log(`Fault proxy listening on http://127.0.0.1:${proxyPort} -> 127.0.0.1:${serverPort}`);
    console.log(`Control API listening on http://127.0.0.1:${controlPort} (GET /status, POST /mode, POST /reset-log)`);

    if (!values["proxy-only"]) {
      const udid = await resolveUDID();
      console.log(`Simulator UDID: ${udid}`);
      await run(["xcrun", "simctl", "bootstatus", udid, "-b"], repoRoot);

      if (!values["no-build"]) {
        console.log("Building & installing ProcrastiMate Debug…");
        await run(
          ["./scripts/run", "-t", udid, "--build-only", "--no-sentry"],
          join(procrastimateDir, "app-ios"),
          undefined,
          true,
        );
        const pmBuilt = await findBuiltApp(join(procrastimateDir, "app-ios/DerivedData/simulator/Build/Products/Debug-iphonesimulator"));
        await assertEmbeddedGroup(pmBuilt.executablePath, "group.com.stefan.shared");
        await run(["xcrun", "simctl", "install", udid, pmBuilt.appPath], repoRoot);
        if (Bun.which("applesimutils")) {
          await run(["applesimutils", "--byId", udid, "--bundle", pmBuilt.bundleId, "--setPermissions", "notifications=YES"], repoRoot).catch(() => {});
        }

        console.log("Building & installing examples/todo-ios --procrastimate…");
        await run(
          [
            "./scripts/run",
            "-t",
            udid,
            "--build-only",
            "--procrastimate",
            "--project",
            values.project!,
            "--section",
            values.section!,
          ],
          join(repoRoot, "examples/todo-ios"),
          undefined,
          true,
        );
        const todoBuilt = await findBuiltApp(join(repoRoot, "examples/todo-ios/DerivedData/simulator/Build/Products/Debug-iphonesimulator"));
        await assertEmbeddedGroup(todoBuilt.executablePath, "group.com.stefan.shared");
        await run(["xcrun", "simctl", "install", udid, todoBuilt.appPath], repoRoot);
      }

      const pmGroup = await appGroupContainer(udid, "com.stefan.procrastimate", "group.com.stefan.shared");
      const todoGroup = await appGroupContainer(udid, "com.stefan.tododemo", "group.com.stefan.shared");
      if (pmGroup !== todoGroup) {
        throw new Error(`App Group container mismatch!\n  ProcrastiMate: ${pmGroup}\n  TodoDemo:      ${todoGroup}`);
      }
      const bridgeDir = join(pmGroup, "procrastimate-feedback");
      if (values.reset) {
        rmSync(bridgeDir, { recursive: true, force: true });
        mkdirSync(bridgeDir, { recursive: true });
        console.log(`Cleared ${bridgeDir}`);
      }
      console.log(`Verified shared App Group container: ${pmGroup}`);
      console.log(`Feedback bridge directory:          ${bridgeDir}`);
    }

    console.log("\nReady. Press Ctrl-C to stop the scratch server and fault proxy.");
    await new Promise(() => {});
  } catch (error) {
    cleanup();
    throw error;
  }
}

await main().catch((error) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
});
