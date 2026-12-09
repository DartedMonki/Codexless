import { lstat, unlink } from "node:fs/promises";
import { createConnection, createServer } from "node:net";
import path from "node:path";

export async function startLocalMenuStatus({ directory, agentActivity, commandJobCount = () => 0, onError = console.error, now = Date.now }) {
  const info = await statIfPresent(directory);
  if (!info) return null;
  if (!info.isDirectory() || info.uid !== process.getuid() || (info.mode & 0o077) !== 0) {
    throw new Error("The menu status directory must be private and owned by the current user");
  }

  const socketPath = path.join(directory, "status.sock");
  const existing = await statIfPresent(socketPath);
  if (existing) {
    if (!existing.isSocket() || existing.uid !== process.getuid()) {
      throw new Error("The menu status path is already in use");
    }
    await checkSocketIsStale(socketPath);
    const current = await statIfPresent(socketPath);
    if (current?.ino === existing.ino && current.dev === existing.dev) await unlink(socketPath);
  }

  let requests = 0;
  let lastRequestAt = null;
  const server = createServer((client) => {
    client.on("error", () => client.destroy());
    client.setTimeout(1_000, () => client.destroy());
    const agents = agentActivity();
    client.end(JSON.stringify({
      version: 1,
      requests,
      lastRequestAt,
      runningAgents: agents.running,
      awaitingApproval: agents.awaitingApproval,
      commandJobs: commandJobCount(),
    }) + "\n");
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(socketPath, () => {
      server.off("error", reject);
      server.on("error", onError);
      resolve();
    });
  });
  server.unref();

  return {
    async trackRequest(run) {
      requests++;
      lastRequestAt = now();
      try {
        return await run();
      } finally {
        requests--;
      }
    },
    close: () => new Promise((resolve) => server.close(resolve)),
  };
}

async function statIfPresent(file) {
  try {
    return await lstat(file);
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
}

function checkSocketIsStale(socketPath) {
  return new Promise((resolve, reject) => {
    const client = createConnection(socketPath);
    client.once("connect", () => {
      client.destroy();
      reject(new Error("A menu status listener is already running"));
    });
    client.once("error", (error) => {
      if (error.code === "ECONNREFUSED" || error.code === "ENOENT") resolve();
      else reject(error);
    });
    client.setTimeout(500, () => client.destroy(new Error("Could not verify the existing menu status socket")));
  });
}
