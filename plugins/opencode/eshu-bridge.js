// eshu-bridge.js -- OpenCode global hooks bridge (V2 runtime: opencode v2.x).
// Default export is a V2 server plugin definition `{ id, setup(context) }`
// with zero external imports (node builtins only). The installer bakes KIT_DIR
// in and copies this single file to ~/.config/opencode/plugins/; hook logic
// stays in the shared bash siblings. Non-gate handlers fail open and never
// throw; `tool.hook("execute.before")` throws only on sibling exit 2.
//
// Shipped V2 mappings:
//   session.hook("prompt")      -> goal-refresh, resume note, owner-order-mint.
//   session.hook("compaction")  -> on-compact warning pushed to input.system.
//   event.subscribe             -> stop-failure note on execution.failed/error.
//   tool.hook("execute.before") -> command-deny, worktree-edit-guard,
//     scheduled-prompt-guard; exit 2 denies the tool call.
//   tool.hook("execute.after")  -> skill-loaded + pr-watch-nudge (`KIT_HARNESS=opencode`).
import { spawn } from "node:child_process";

const KIT_DIR = "%%KIT_DIR%%";
const SIBLING_TIMEOUT_MS = 15_000;
const EDIT_TOOLS = new Set(["edit", "write", "edit_file", "write_file", "multiedit", "apply_patch"]);
const SCHED_TOOL_RE = /(?:schedule|cron|subagent|task|start_session)/;
const PATCH_FILE_RE = /^\*\*\* (?:(?:Add|Update|Delete) File|Move to):\s*(.+)$/;

class GateDeniedError extends Error {}

function resolveKitDir() {
  const override = typeof process !== "undefined" ? process.env?.ESHU_KIT_DIR : undefined;
  return typeof override === "string" && override !== "" ? override : KIT_DIR;
}

function siblingTimeoutMs() {
  const raw = Number(process.env.OPENCODE_BRIDGE_TIMEOUT_MS);
  return Number.isInteger(raw) && raw > 0 ? raw : SIBLING_TIMEOUT_MS;
}

const asText = (v) => (typeof v === "string" ? v : "");
const joinKit = (kitDir, name) => `${asText(kitDir)}/hooks/${name}`;

function buildPromptEnvelope({ sessionID, text, cwd }) {
  return {
    hook_event_name: "UserPromptSubmit",
    prompt: asText(text),
    session_id: asText(sessionID),
    cwd: asText(cwd),
    transcript_path: null,
  };
}

function buildStopEnvelope({ sessionID, cwd, error }) {
  const err = error && typeof error === "object" ? error : {};
  const data = err.data && typeof err.data === "object" ? err.data : {};
  const status = typeof err.status === "number" ? String(err.status) : asText(err.status);
  return {
    hook_event_name: "StopFailure",
    session_id: asText(sessionID),
    cwd: asText(cwd),
    failure_category: status !== "" ? status : asText(err.type) || asText(err.name) || "unknown",
    failure_details: asText(err.message) || asText(data.message),
  };
}

function buildSkillLoadedEnvelope({ sessionID, skill, cwd }) {
  return {
    hook_event_name: "PostToolUse",
    tool_name: "Skill",
    session_id: asText(sessionID),
    cwd: asText(cwd),
    tool_input: { skill: asText(skill) },
  };
}

function extractContext(stdout) {
  if (typeof stdout !== "string" || stdout.trim() === "") return null;
  try {
    const context = JSON.parse(stdout)?.hookSpecificOutput?.additionalContext;
    return typeof context === "string" && context !== "" ? context : null;
  } catch {
    return null;
  }
}

function extractSkillName(event) {
  const tool = asText(event?.tool).toLowerCase();
  const input = event?.input && typeof event.input === "object" ? event.input : {};
  if (tool === "skill") {
    return (asText(input.name) || asText(input.skill) || asText(input.skill_name)).trim();
  }
  if (tool === "read" || tool === "read_file" || tool === "view_file") {
    const fp = asText(input.filePath) || asText(input.file_path) || asText(input.path);
    const match = fp.match(/(?:^|[/\\])([A-Za-z0-9._-]+)[/\\]SKILL\.md$/);
    return match ? match[1] : "";
  }
  return "";
}

function extractEditPaths(tool, input) {
  if (tool === "apply_patch") {
    const patch = asText(input.patchText) || asText(input.patch);
    const paths = [];
    for (const line of patch.split(/\r?\n/)) {
      const m = line.match(PATCH_FILE_RE);
      if (m && m[1].trim() !== "") paths.push(m[1].trim());
    }
    return paths;
  }
  const fp = asText(input.filePath) || asText(input.file_path) || asText(input.path);
  return fp !== "" ? [fp] : [];
}

// Spawn with explicit stdin close and timeout kill so a hung sibling never
// wedges OpenCode. Resolves { code, stdout, stderr } or null on failure.
function runSiblingResult(kitDir, name, payload) {
  return new Promise((resolve) => {
    let done = false;
    let timer;
    const finish = (value) => {
      if (done) return;
      done = true;
      if (timer !== undefined) clearTimeout(timer);
      resolve(value);
    };
    let child;
    try {
      child = spawn("/bin/bash", [joinKit(kitDir, name)], {
        stdio: ["pipe", "pipe", "pipe"],
        env: { ...process.env, KIT_HARNESS: "opencode" },
        detached: true,
      });
    } catch {
      finish(null);
      return;
    }
    let stdout = "";
    let stderr = "";
    timer = setTimeout(() => {
      try {
        if (typeof child.pid === "number" && child.pid > 0) process.kill(-child.pid, "SIGKILL");
        else child.kill("SIGKILL");
      } catch {
        try {
          child.kill("SIGKILL");
        } catch {}
      }
      finish(null);
    }, siblingTimeoutMs());
    if (typeof timer.unref === "function") timer.unref();
    child.stdout.on("data", (chunk) => { stdout += chunk; });
    child.stderr.on("data", (chunk) => { stderr += chunk; });
    child.stdout.on("error", () => finish(null));
    child.stderr.on("error", () => finish(null));
    child.on("error", () => finish(null));
    child.stdin.on("error", () => finish(null));
    child.on("close", (code) => finish({ code, stdout, stderr }));
    try {
      child.stdin.write(JSON.stringify(payload));
      child.stdin.end();
    } catch {
      finish(null);
    }
  });
}

async function runSibling(kitDir, name, payload) {
  const res = await runSiblingResult(kitDir, name, payload);
  return res && res.code === 0 ? res.stdout : null;
}

async function resolveCwd(resolveDir, sessionID, preferredDir) {
  if (typeof preferredDir === "string" && preferredDir !== "") return preferredDir;
  try {
    const dir = await resolveDir(sessionID);
    return typeof dir === "string" ? dir : "";
  } catch {
    return "";
  }
}

async function handlePrompt(deps, input) {
  try {
    if (typeof input?.sessionID !== "string") return "silent";
    const prompt = input?.prompt;
    if (!prompt || typeof prompt.text !== "string" || prompt.text === "") return "silent";
    const cwd = await resolveCwd(deps.resolveDir, input.sessionID);
    const envelope = buildPromptEnvelope({ sessionID: input.sessionID, text: prompt.text, cwd });
    const kitDir = resolveKitDir();
    let changed = false;
    for (const hookName of ["goal-refresh.sh", "owner-order-mint.sh"]) {
      const context = extractContext(await runSibling(kitDir, hookName, envelope));
      if (context !== null && !prompt.text.includes(context)) {
        prompt.text = `${prompt.text}\n\n${context}`;
        changed = true;
      }
    }
    return changed ? "restated" : "silent";
  } catch {
    return "silent";
  }
}

async function handleCompaction(deps, input) {
  try {
    if (typeof input?.sessionID !== "string" || !Array.isArray(input?.system)) return "silent";
    const cwd = await resolveCwd(deps.resolveDir, input.sessionID);
    const envelope = buildPromptEnvelope({ sessionID: input.sessionID, text: "", cwd });
    const context = extractContext(await runSibling(resolveKitDir(), "on-compact.sh", envelope));
    if (context === null) return "silent";
    if (input.system.some((b) => b && typeof b.text === "string" && (b.text === context || b.text.includes("CONTEXT WAS COMPACTED")))) return "silent";
    input.system.push({ type: "text", text: context });
    return "appended";
  } catch {
    return "silent";
  }
}

async function handleSessionEvent(deps, sessions, event) {
  try {
    if (!event || typeof event !== "object") return "ignored";
    const data =
      (event.data && typeof event.data === "object" && event.data) ||
      (event.properties && typeof event.properties === "object" && event.properties) ||
      {};
    const locDir = asText(event.location?.directory);
    if (event.type === "session.created") {
      sessions.note(asText(data.sessionID) || asText(data.info?.id), locDir || asText(data.info?.directory));
      return "noted";
    }
    if (event.type !== "session.execution.failed" && event.type !== "session.error") return "ignored";
    const sessionID = asText(data.sessionID);
    if (sessionID === "") return "ignored";
    const cwd = await resolveCwd(deps.resolveDir, sessionID, locDir);
    const stdout = await runSibling(
      resolveKitDir(),
      "stop-failure.sh",
      buildStopEnvelope({ sessionID, cwd, error: data.error }),
    );
    return stdout === null ? "silent" : "recorded";
  } catch {
    return "silent";
  }
}

async function runGate(kitDir, hookName, payload, fallbackMsg) {
  const res = await runSiblingResult(kitDir, hookName, payload);
  if (res && res.code === 2) {
    throw new GateDeniedError(res.stderr.trim() || fallbackMsg);
  }
}

async function handleToolBefore(deps, event) {
  try {
    if (!event || typeof event !== "object") return "ignored";
    const tool = asText(event.tool).toLowerCase();
    if (tool === "") return "ignored";
    const input = event.input && typeof event.input === "object" ? event.input : {};
    const sessionID = asText(event.sessionID);
    const cwd = await resolveCwd(deps.resolveDir, sessionID);
    const kitDir = resolveKitDir();
    if (tool === "bash" || tool === "shell") {
      const cmd = asText(input.command) || asText(input.cmd);
      if (cmd === "") return "ignored";
      await runGate(
        kitDir,
        "command-deny.sh",
        { hook_event_name: "PreToolUse", tool_name: "Bash", session_id: sessionID, cwd, tool_input: { command: cmd } },
        "blocked by command-deny",
      );
      return "checked";
    }
    if (EDIT_TOOLS.has(tool)) {
      const paths = extractEditPaths(tool, input);
      for (const fp of paths) {
        await runGate(
          kitDir,
          "worktree-edit-guard.sh",
          { hook_event_name: "PreToolUse", tool_name: "Edit", session_id: sessionID, cwd, tool_input: { file_path: fp } },
          "blocked by worktree-edit-guard",
        );
      }
      return paths.length > 0 ? "checked" : "ignored";
    }
    if (SCHED_TOOL_RE.test(tool)) {
      await runGate(
        kitDir,
        "scheduled-prompt-guard.sh",
        { hook_event_name: "PreToolUse", tool_name: asText(event.tool), session_id: sessionID, cwd, tool_input: input },
        "blocked by scheduled-prompt-guard",
      );
      return "checked";
    }
    return "ignored";
  } catch (err) {
    if (err instanceof GateDeniedError) throw err;
    return "silent";
  }
}

async function handleToolAfter(deps, event) {
  try {
    if (!event || event.status !== "completed") return "ignored";
    if (typeof event.sessionID !== "string" || event.sessionID === "") return "ignored";
    const skill = extractSkillName(event);
    if (skill !== "") {
      const cwd = await resolveCwd(deps.resolveDir, event.sessionID);
      const stdout = await runSibling(
        resolveKitDir(),
        "skill-loaded.sh",
        buildSkillLoadedEnvelope({ sessionID: event.sessionID, skill, cwd }),
      );
      return stdout === null ? "silent" : "recorded";
    }
    const tool = asText(event.tool).toLowerCase();
    if (tool === "bash" || tool === "shell") {
      const input = event.input && typeof event.input === "object" ? event.input : {};
      const cmd = asText(input.command) || asText(input.cmd);
      const out = asText(event.output);
      if (cmd !== "" && (cmd.includes("pr create") || cmd.includes("watch-pr.sh") || cmd.includes("pr-watch") || out.includes("/pull/"))) {
        const cwd = await resolveCwd(deps.resolveDir, event.sessionID);
        const stdout = await runSibling(resolveKitDir(), "pr-watch-nudge.sh", {
          hook_event_name: "PostToolUse",
          tool_name: "Bash",
          session_id: event.sessionID,
          cwd,
          tool_input: { command: cmd },
          tool_response: { stdout: out },
        });
        const ctx = extractContext(stdout);
        if (ctx !== null && typeof event.output === "string" && !event.output.includes(ctx)) {
          event.output = `${event.output}\n\n${ctx}`;
        }
        return stdout === null ? "silent" : "recorded";
      }
    }
    return "ignored";
  } catch {
    return "silent";
  }
}

function createSessionDirs(context) {
  const dirs = new Map();
  const fallbackDir = asText(context?.location?.directory) || asText(context?.directory);
  return {
    note(sessionID, directory) {
      if (typeof sessionID === "string" && sessionID !== "" && typeof directory === "string" && directory !== "") {
        dirs.set(sessionID, directory);
      }
    },
    resolve() {
      return async (sessionID) => {
        if (typeof sessionID === "string" && dirs.has(sessionID)) return dirs.get(sessionID);
        if (typeof sessionID === "string" && sessionID !== "" && typeof context?.session?.get === "function") {
          try {
            const info = await context.session.get({ sessionID });
            const dir = asText(info?.directory) || asText(info?.location?.directory);
            if (dir !== "") {
              dirs.set(sessionID, dir);
              return dir;
            }
          } catch {}
        }
        return fallbackDir;
      };
    },
  };
}

async function safeDispose(handle) {
  try {
    if (handle && typeof handle.dispose === "function") await handle.dispose();
  } catch {}
}

export default {
  id: "eshu-bridge",
  async setup(context) {
    const sessions = createSessionDirs(context);
    const deps = { resolveDir: sessions.resolve() };
    const handles = [];
    const controller = new AbortController();

    if (typeof context?.session?.hook === "function") {
      try { handles.push(await context.session.hook("prompt", async (input) => { await handlePrompt(deps, input); })); } catch {}
      try { handles.push(await context.session.hook("compaction", async (input) => { await handleCompaction(deps, input); })); } catch {}
    }
    if (typeof context?.tool?.hook === "function") {
      try { handles.push(await context.tool.hook("execute.before", async (event) => { await handleToolBefore(deps, event); })); } catch {}
      try { handles.push(await context.tool.hook("execute.after", async (event) => { await handleToolAfter(deps, event); })); } catch {}
    }

    let eventLoop = null;
    if (typeof context?.event?.subscribe === "function") {
      eventLoop = (async () => {
        try {
          const stream = context.event.subscribe({
            types: ["session.created", "session.execution.failed", "session.error"],
            signal: controller.signal,
          });
          if (stream && typeof stream[Symbol.asyncIterator] === "function") {
            for await (const ev of stream) await handleSessionEvent(deps, sessions, ev);
          }
        } catch {}
      })();
    }

    return async () => {
      await new Promise((r) => setTimeout(r, 15));
      controller.abort();
      for (const h of handles) await safeDispose(h);
      if (eventLoop) {
        try { await eventLoop; } catch {}
      }
    };
  },
};
