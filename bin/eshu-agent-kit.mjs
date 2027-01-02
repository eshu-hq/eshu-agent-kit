#!/usr/bin/env node
// bin/eshu-agent-kit.mjs — Thin zero-dependency npx/CLI wrapper for install.sh.
// Stages this package into ~/.local/share/eshu-agent-kit/versions/<VERSION>/
// so harnesses never link into a transient npm _npx cache, then delegates to
// the staged install.sh (single source of truth).
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const pkgRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const pkg = JSON.parse(fs.readFileSync(path.join(pkgRoot, "package.json"), "utf8"));
const versionText = fs.existsSync(path.join(pkgRoot, "VERSION"))
  ? fs.readFileSync(path.join(pkgRoot, "VERSION"), "utf8").trim()
  : `v${pkg.version}`;

function dataDir() {
  const override = (process.env.ESHU_AGENT_KIT_DATA_DIR || "").trim();
  if (override) return override;
  const xdg = (process.env.XDG_DATA_HOME || "").trim();
  const base = xdg || path.join(process.env.HOME || os.homedir(), ".local", "share");
  return path.join(base, "eshu-agent-kit");
}

function copyTree(src, dst) {
  fs.mkdirSync(dst, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    if (entry.name === ".git" || entry.name === "__pycache__" || entry.name === ".DS_Store") {
      continue;
    }
    const s = path.join(src, entry.name);
    const d = path.join(dst, entry.name);
    if (entry.isDirectory()) {
      copyTree(s, d);
    } else if (entry.isSymbolicLink()) {
      fs.symlinkSync(fs.readlinkSync(s), d);
    } else if (entry.isFile()) {
      fs.copyFileSync(s, d);
      fs.chmodSync(d, fs.statSync(s).mode & 0o777);
    }
  }
}

function stagePackage() {
  const vdir = path.join(dataDir(), "versions");
  const dest = path.join(vdir, versionText);
  fs.mkdirSync(vdir, { recursive: true });
  const tmp = fs.mkdtempSync(path.join(vdir, `.stage-${versionText}-`));
  const tree = path.join(tmp, "tree");
  try {
    fs.mkdirSync(tree, { recursive: true });
    const entries = [
      ".agy",
      ".claude",
      ".claude-plugin",
      ".codex",
      ".cursor",
      ".opencode",
      "agents",
      "bin",
      "docs",
      "hooks",
      "plugins",
      "rules",
      "scripts",
      "skills",
      "templates",
      "install.sh",
      "VERSION",
      "README.md",
      "CHANGELOG.md",
      "CONTRIBUTING.md",
      "LICENSE",
      "NOTICE",
      "SECURITY.md",
      "package.json",
    ];
    for (const item of entries) {
      const s = path.join(pkgRoot, item);
      if (!fs.existsSync(s)) continue;
      const st = fs.lstatSync(s);
      const d = path.join(tree, item);
      if (st.isDirectory()) {
        copyTree(s, d);
      } else {
        fs.copyFileSync(s, d);
        fs.chmodSync(d, st.mode & 0o777);
      }
    }
    fs.chmodSync(path.join(tree, "install.sh"), 0o755);
    const backup = `${dest}.old.${process.pid}`;
    if (fs.existsSync(dest)) {
      fs.rmSync(backup, { recursive: true, force: true });
      fs.renameSync(dest, backup);
    }
    try {
      fs.renameSync(tree, dest);
    } catch (err) {
      if (fs.existsSync(backup)) fs.renameSync(backup, dest);
      throw err;
    }
    fs.rmSync(backup, { recursive: true, force: true });
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  return dest;
}

const rawArgs = process.argv.slice(2);
if (rawArgs.length === 1 && (rawArgs[0] === "-v" || rawArgs[0] === "--version")) {
  process.stdout.write(`${versionText}\n`);
  process.exit(0);
}

let fromCheckout = false;
let hasExplicitVersion = false;
const args = [];
for (let i = 0; i < rawArgs.length; i += 1) {
  const a = rawArgs[i];
  if (a === "--from-checkout") {
    fromCheckout = true;
    continue;
  }
  if (a === "--version" || a.startsWith("--version=")) {
    hasExplicitVersion = true;
  }
  if (i === 0 && a === "install") {
    continue;
  }
  if (i === 0 && a === "doctor") {
    args.push("--doctor");
    continue;
  }
  if (i === 0 && a === "uninstall") {
    args.push("--uninstall");
    continue;
  }
  args.push(a);
}

const isHelp = args.length === 1 && (args[0] === "-h" || args[0] === "--help");
let targetRoot = pkgRoot;
const env = { ...process.env };
if (!fromCheckout && !hasExplicitVersion && !isHelp) {
  targetRoot = stagePackage();
  env.ESHU_AGENT_KIT_STAGED = "1";
}

const res = spawnSync("bash", [path.join(targetRoot, "install.sh"), ...args], {
  stdio: "inherit",
  env,
});
if (res.error) {
  process.stderr.write(`eshu-agent-kit: failed to run install.sh: ${res.error.message}\n`);
  process.exit(1);
}
process.exit(res.status ?? 1);
