import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { chmod, lstat, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createConnection } from "node:net";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { startLocalMenuStatus } from "../src/local-menu-status.mjs";

async function readStatus(directory) {
  const socket = createConnection(path.join(directory, "status.sock"));
  socket.setEncoding("utf8");
  let response = "";
  for await (const chunk of socket) response += chunk;
  return JSON.parse(response);
}

test("the menu reports aggregate live activity and releases failed requests", { skip: process.platform === "win32" }, async () => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "cl-menu-"));
  let now = 50;
  let activity = { running: 0, awaitingApproval: 0 };
  let commandJobs = 0;
  let menu;
  try {
    menu = await startLocalMenuStatus({ directory, agentActivity: () => activity, commandJobCount: () => commandJobs, now: () => now });
    assert.deepEqual(await readStatus(directory), {
      version: 1, requests: 0, lastRequestAt: null, runningAgents: 0, awaitingApproval: 0, commandJobs: 0,
    });
    const pending = Promise.withResolvers();
    const request = menu.trackRequest(() => pending.promise);
    activity = { running: 2, awaitingApproval: 1 };
    commandJobs = 1;
    assert.deepEqual(await readStatus(directory), {
      version: 1, requests: 1, lastRequestAt: 50, runningAgents: 2, awaitingApproval: 1, commandJobs: 1,
    });
    pending.resolve("result");
    assert.equal(await request, "result");
    now = 70;
    await assert.rejects(menu.trackRequest(() => { throw new Error("tool error"); }), /tool error/);
    assert.deepEqual(await readStatus(directory), {
      version: 1, requests: 0, lastRequestAt: 70, runningAgents: 2, awaitingApproval: 1, commandJobs: 1,
    });
    await assert.rejects(startLocalMenuStatus({ directory, agentActivity: () => activity }), /already running/);
    assert.equal((await readStatus(directory)).lastRequestAt, 70);
  } finally {
    await menu?.close();
    await rm(directory, { recursive: true });
  }
});

test("the menu listener can rebind its private socket after a crash", { skip: process.platform === "win32", timeout: 5_000 }, async () => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "cl-menu-"));
  const source = new URL("../src/local-menu-status.mjs", import.meta.url).href;
  const child = spawn(process.execPath, ["--input-type=module", "-e", `
    import { startLocalMenuStatus } from ${JSON.stringify(source)};
    await startLocalMenuStatus({ directory: process.argv[1], agentActivity: () => ({ running: 0, awaitingApproval: 0 }) });
    process.send("ready");
    process.on("message", () => {});
  `, directory], { stdio: ["ignore", "ignore", "inherit", "ipc"] });
  const exited = once(child, "exit");
  let menu;
  try {
    await Promise.race([
      once(child, "message"),
      exited.then(() => { throw new Error("Fixture exited before listening"); }),
    ]);
    assert.equal(child.kill("SIGKILL"), true);
    await exited;
    assert.equal((await lstat(path.join(directory, "status.sock"))).isSocket(), true);
    menu = await startLocalMenuStatus({ directory, agentActivity: () => ({ running: 0, awaitingApproval: 0 }) });
    assert.equal((await readStatus(directory)).version, 1);
  } finally {
    child.kill("SIGKILL");
    await exited;
    await menu?.close();
    await rm(directory, { recursive: true });
  }
});

test("the listener is optional and protects unrelated files", { skip: process.platform === "win32" }, async () => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "cl-menu-"));
  try {
    assert.equal(await startLocalMenuStatus({ directory: path.join(directory, "absent") }), null);
    await chmod(directory, 0o755);
    await assert.rejects(startLocalMenuStatus({ directory }), /must be private/);
    await chmod(directory, 0o700);
    await writeFile(path.join(directory, "status.sock"), "existing file");
    await assert.rejects(startLocalMenuStatus({ directory }), /already in use/);
  } finally {
    await rm(directory, { recursive: true });
  }
});
