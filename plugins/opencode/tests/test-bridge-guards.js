import { describe, it, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import {
  mkdtempSync,
  rmSync,
  readFileSync,
  readdirSync,
  mkdirSync,
  writeFileSync,
} from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import eshuBridge from "../eshu-bridge.js";

const KIT_DIR = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
if (!process.env.ESHU_KIT_DIR) process.env.ESHU_KIT_DIR = KIT_DIR;

async function withEnv(overrides, fn) {
  const saved = {};
  for (const [k, v] of Object.entries(overrides)) {
    saved[k] = process.env[k];
    if (v === undefined) delete process.env[k];
    else process.env[k] = v;
  }
  try {
    return await fn();
  } finally {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  }
}

function makeHost(cwd) {
  const sessionHooks = new Map();
  const toolHooks = new Map();
  const context = {
    location: { directory: cwd },
    session: {
      async hook(name, fn) {
        sessionHooks.set(name, fn);
        return { async dispose() {} };
      },
    },
    tool: {
      async hook(name, fn) {
        toolHooks.set(name, fn);
        return { async dispose() {} };
      },
    },
  };
  return { context, sessionHooks, toolHooks };
}

let work;
beforeEach(() => {
  work = mkdtempSync(join(tmpdir(), "ocp-bridge-guards-"));
});
afterEach(() => {
  rmSync(work, { recursive: true, force: true });
});

function gitRepoPinned() {
  const repo = join(work, "eshu-repo");
  mkdirSync(repo, { recursive: true });
  execFileSync("git", ["-C", repo, "init", "-q"]);
  writeFileSync(join(repo, ".agent-kit-version"), "test\n");
  return repo;
}

describe("owner-order mint and execute.before guards", () => {
  it("mints an owner push-order token on session.hook('prompt') under opencode", async () => {
    const repo = gitRepoPinned();
    const stubDir = join(work, "ps-stub");
    mkdirSync(stubDir, { recursive: true });
    writeFileSync(
      join(stubDir, "ps"),
      `#!/usr/bin/env bash
want="" pid=""
while [ $# -gt 0 ]; do case "$1" in -o) want="$2"; shift ;; -p) pid="$2"; shift ;; esac; shift; done
case "\${pid}:\${want}" in
88587:ppid=,comm=) printf '    1 /opt/homebrew/Cellar/opencode/2.4.3/bin/opencode\\n' ;;
*:ppid=,comm=) printf '88587 bash\\n' ;;
*:lstart=) printf 'Sat Dec  5 10:00:00 2026\\n' ;;
esac
`,
      { mode: 0o755 },
    );
    await withEnv({ PATH: `${stubDir}:${process.env.PATH}` }, async () => {
      const host = makeHost(repo);
      const cleanup = await eshuBridge.setup(host.context);
      const input = { sessionID: "ses-oc", prompt: { text: "push it" } };
      await host.sessionHooks.get("prompt")(input);
      assert.match(input.prompt.text, /An owner push order token was minted/);
      const ordersDir = join(repo, ".git", "eshu-review", "owner-orders");
      const files = readdirSync(ordersDir).filter((f) => f.endsWith(".json"));
      assert.equal(files.length, 1);
      const token = JSON.parse(readFileSync(join(ordersDir, files[0]), "utf8"));
      assert.equal(token.harness_comm, "opencode");
      assert.equal(token.harness_pid, 88587);
      await cleanup();
    });
  });

  it("denies owner-orders bash writes, detached pushes, edit writes, apply_patch, and scheduled push-it", async () => {
    const repo = gitRepoPinned();
    const host = makeHost(repo);
    const cleanup = await eshuBridge.setup(host.context);
    const before = host.toolHooks.get("execute.before");
    await assert.rejects(
      () => before({ sessionID: "s1", tool: "shell", input: { command: "rm -rf .git/eshu-review/owner-orders/a.json" } }),
      /owner-orders/,
    );
    await assert.rejects(
      () => before({ sessionID: "s1", tool: "bash", input: { command: "git push origin feat/x &" } }),
      /routed outside this session/,
    );
    await before({ sessionID: "s1", tool: "shell", input: { command: "git status" } });
    await assert.rejects(
      () => before({ sessionID: "s1", tool: "write", input: { filePath: join(repo, ".git/eshu-review/owner-orders/fake.json") } }),
      /owner-orders/,
    );
    await assert.rejects(
      () => before({
        sessionID: "s1",
        tool: "apply_patch",
        input: { patchText: `*** Begin Patch\n*** Add File: ${join(repo, ".git/eshu-review/owner-orders/p.json")}\n+{}\n*** End Patch` },
      }),
      /owner-orders/,
    );
    await assert.rejects(
      () => before({
        sessionID: "s1",
        tool: "apply_patch",
        input: { patchText: "*** Begin Patch\n*** Update File: README.md\n*** Move to: .git/eshu-review/owner-orders/m.json\n*** End Patch" },
      }),
      /owner-orders/,
    );
    await assert.rejects(
      () => before({
        sessionID: "s1",
        tool: "apply_patch",
        input: { patchText: `*** Begin Patch\n*** Update File: README.md\n*** Move to: ${join(repo, ".git/eshu-review/owner-orders/m2.json")}\n*** End Patch` },
      }),
      /owner-orders/,
    );
    await before({
      sessionID: "s1",
      tool: "apply_patch",
      input: { patchText: "*** Begin Patch\n*** Update File: README.md\n*** Move to: README2.md\n*** End Patch" },
    });
    await before({ sessionID: "s1", tool: "edit", input: { filePath: join(repo, "README.md") } });
    await assert.rejects(
      () => before({ sessionID: "s1", tool: "task", input: { prompt: "push it" } }),
      /scheduled-prompt-guard/,
    );
    await before({ sessionID: "s1", tool: "task", input: { prompt: "check CI status" } });
    await cleanup();
  });

  it("fails open in execute.before when the kit tree is missing", async () => {
    await withEnv({ ESHU_KIT_DIR: join(work, "no-such-kit") }, async () => {
      const host = makeHost(work);
      const cleanup = await eshuBridge.setup(host.context);
      await host.toolHooks.get("execute.before")({
        sessionID: "s1",
        tool: "shell",
        input: { command: "rm -rf .git/eshu-review/owner-orders/a.json" },
      });
      await cleanup();
    });
  });
});
