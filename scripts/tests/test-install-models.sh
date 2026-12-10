#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 eshu-hq
#
# Behavioural tests for interactive and scripted model discovery and selection
# in install.sh across OpenCode, Codex, Claude, Muse, Agy, and Cursor.
set -euo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
unset XDG_CONFIG_HOME XDG_CACHE_HOME ESHU_INSTALL_INTERACTIVE

passed=0
failed=0
ok() {
	printf 'ok - %s\n' "$1"
	passed=$((passed + 1))
}
no() {
	printf 'not ok - %s\n' "$1"
	failed=$((failed + 1))
}

make_fake_opencode() { # <bin_dir> <models_file>
	local bdir="$1" mfile="$2"
	mkdir -p "$bdir"
	cat >"$bdir/opencode" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "models" ]; then
	cat "$mfile"
	exit 0
fi
exit 1
EOF
	chmod +x "$bdir/opencode"
}

make_failing_opencode() { # <bin_dir>
	local bdir="$1"
	mkdir -p "$bdir"
	cat >"$bdir/opencode" <<'EOF'
#!/usr/bin/env bash
echo "opencode server error" >&2
exit 1
EOF
	chmod +x "$bdir/opencode"
}

role_count="$(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["roles"]))' "$kit/agents/roles.json")"

# 1. OpenCode live discovery (small list <= 25): prints numbered list + variant
#    hints from models.json cache, supports N and N#variant picks, and warns
#    when kit defaults are absent from available models.
b1="$work/bin1"
cat >"$work/models1.txt" <<'EOF'
github-copilot/claude-haiku-5.5
github-copilot/claude-opus-5.5
github-copilot/claude-sonnet-5.5
google/gemini-4-neon
EOF
make_fake_opencode "$b1" "$work/models1.txt"
h1="$work/home1"
mkdir -p "$h1/.cache/opencode"
cat >"$h1/.cache/opencode/models.json" <<'JSON'
{
  "github-copilot": {
    "models": {
      "claude-sonnet-5.5": {
        "reasoning": true,
        "reasoning_options": [
          {"type": "effort", "values": ["low", "medium", "high"]}
        ]
      }
    }
  }
}
JSON
# Provide main=3, then 11 roles: pick 1 for first role (arbiter-eshu) and 3#high for rest.
ans1="3\n1\n"
for _ in $(seq 2 "$role_count"); do ans1="${ans1}3#high\n"; done
# shellcheck disable=SC2059
printf "$ans1" | PATH="$b1:$PATH" HOME="$h1" "$kit/install.sh" --agents --global opencode >"$work/out1" 2>"$work/err1" || no "case 1 exited 0"
rg -q '1\) github-copilot/claude-haiku-5\.5' "$work/err1" &&
	ok "opencode small list displays numbered discovered models" || no "opencode small list displays numbered discovered models"
rg -q 'claude-sonnet-5\.5.*low\|medium\|high' "$work/err1" &&
	ok "opencode list annotates reasoning effort variants from models.json" || no "opencode list annotates reasoning effort variants from models.json"
rg -q 'warning:.*not in opencode models' "$work/err1" &&
	ok "opencode warns when kit defaults are unavailable" || no "opencode warns when kit defaults are unavailable"
rg -q '"model": "github-copilot/claude-sonnet-5\.5"' "$h1/.config/opencode/opencode.jsonc" &&
	ok "opencode numbered pick sets main model in opencode.jsonc" || no "opencode numbered pick sets main model in opencode.jsonc"
rg -q '^model: github-copilot/claude-haiku-5\.5$' "$h1/.config/opencode/agents/arbiter-eshu.md" &&
	ok "opencode numbered pick sets agent model" || no "opencode numbered pick sets agent model"
rg -q '^model: github-copilot/claude-sonnet-5\.5#high$' "$h1/.config/opencode/agents/develop-eshu.md" &&
	ok "opencode N#variant pick appends variant suffix" || no "opencode N#variant pick appends variant suffix"

# 2. OpenCode #variant availability check: when base model IS in opencode models,
#    kit defaults with #low/#high/#max must NOT trigger an unavailable warning.
b2="$work/bin2"
cat >"$work/models2.txt" <<'EOF'
deepseek/deepseek-flash
deepseek/deepseek-v4-pro
minimax-coding-plan/MiniMax-M3.1-Flash
EOF
make_fake_opencode "$b2" "$work/models2.txt"
h2="$work/home2"
PATH="$b2:$PATH" HOME="$h2" "$kit/install.sh" --agents --global opencode </dev/null >"$work/out2" 2>"$work/err2" || no "case 2 exited 0"
if rg -q 'warning:.*not in opencode models' "$work/err2"; then
	no "opencode strips #variant before checking model availability"
else
	ok "opencode strips #variant before checking model availability"
fi

# 3. OpenCode large catalog (> 25 models across multiple providers): shows
#    provider summary instead of flooding, supports /query filtering that
#    persists across prompts, handles bad/empty/out-of-range inputs cleanly.
b3="$work/bin3"
: >"$work/models3.txt"
for i in $(seq -w 1 20); do printf 'amazon-bedrock/model-%s\n' "$i" >>"$work/models3.txt"; done
printf 'github-copilot/claude-haiku-5.5\n' >>"$work/models3.txt"
printf 'github-copilot/claude-sonnet-5.5\n' >>"$work/models3.txt"
printf 'github-copilot/claude-opus-5.5\n' >>"$work/models3.txt"
for i in $(seq -w 1 5); do printf 'google/gemini-%s\n' "$i" >>"$work/models3.txt"; done
make_fake_opencode "$b3" "$work/models3.txt"
h3="$work/home3"
# Sequence:
#   main: try number before filtering ("1"), try missing filter ("/nope"), filter "/copilot",
#         try out-of-range ("99"), then pick "3" (claude-sonnet-5.5, sorted after opus).
#   arbiter-eshu: filter "/google", pick "1" (google/gemini-1).
#   remaining roles: pick "2#high" from the active /google view (persisted across prompts!).
ans3="1\n/nope\n/copilot\n99\n3\n/google\n1\n"
for _ in $(seq 2 "$role_count"); do ans3="${ans3}2#high\n"; done
# shellcheck disable=SC2059
printf "$ans3" | PATH="$b3:$PATH" HOME="$h3" "$kit/install.sh" --agents --global opencode >"$work/out3" 2>"$work/err3" || no "case 3 exited 0"
rg -q 'amazon-bedrock \(20\)' "$work/err3" && rg -q 'github-copilot \(3\)' "$work/err3" &&
	ok "opencode large list shows provider summary with counts" || no "opencode large list shows provider summary with counts"
rg -q 'no numbered list' "$work/err3" &&
	ok "number before active list prints guidance and reprompts" || no "number before active list prints guidance and reprompts"
rg -q 'no models matching' "$work/err3" &&
	ok "unmatched /query prints message and reprompts" || no "unmatched /query prints message and reprompts"
rg -q 'invalid selection' "$work/err3" &&
	ok "out-of-range number prints error and reprompts" || no "out-of-range number prints error and reprompts"
rg -q '"model": "github-copilot/claude-sonnet-5\.5"' "$h3/.config/opencode/opencode.jsonc" &&
	ok "/copilot filter selects main model by number" || no "/copilot filter selects main model by number"
rg -q '^model: google/gemini-1$' "$h3/.config/opencode/agents/arbiter-eshu.md" &&
	ok "/google filter selects arbiter model by number" || no "/google filter selects arbiter model by number"
rg -q '^model: google/gemini-2#high$' "$h3/.config/opencode/agents/develop-eshu.md" &&
	ok "active filtered list persists across subsequent prompts" || no "active filtered list persists across subsequent prompts"

# 4. OpenCode fallback when opencode CLI fails: falls back to kit defaults and
#    still allows numbered selection without crashing.
b4="$work/bin4"
make_failing_opencode "$b4"
h4="$work/home4"
# Pick model 1 from kit-defaults fallback for main + every role.
ans4="1\n"
for _ in $(seq 1 "$role_count"); do ans4="${ans4}1\n"; done
# shellcheck disable=SC2059
printf "$ans4" | PATH="$b4:$PATH" HOME="$h4" "$kit/install.sh" --agents --global opencode >"$work/out4" 2>"$work/err4" || no "case 4 exited 0"
rg -q 'kit defaults' "$work/err4" &&
	ok "failing opencode CLI falls back cleanly to kit defaults" || no "failing opencode CLI falls back cleanly to kit defaults"
rg -q '^model: deepseek/deepseek-flash#low$' "$h4/.config/opencode/agents/develop-eshu.md" &&
	ok "fallback numbered selection writes valid model" || no "fallback numbered selection writes valid model"

# 4b. OpenCode v1 compatibility: when --standalone is rejected, discovery
#     falls back to plain `opencode models` and still succeeds.
b4b="$work/bin4b"
mkdir -p "$b4b"
cat >"$b4b/opencode" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "models" ] && [ "\${2:-}" = "--standalone" ]; then
	echo "Unrecognized flag: --standalone" >&2
	exit 2
fi
if [ "\${1:-}" = "models" ]; then
	cat "$work/models1.txt"
	exit 0
fi
exit 1
EOF
chmod +x "$b4b/opencode"
h4b="$work/home4b"
PATH="$b4b:$PATH" HOME="$h4b" "$kit/install.sh" --agents --global opencode </dev/null >"$work/out4b" 2>"$work/err4b" || no "case 4b exited 0"
rg -q '1\) github-copilot/claude-haiku-5\.5' "$work/err4b" &&
	ok "opencode discovery falls back from --standalone to plain models for v1 CLIs" ||
	no "opencode discovery falls back from --standalone to plain models for v1 CLIs"

# 5. Interactive tier mode on OpenCode (large catalog):
#    Unavailable defaults -> defaults to tier mode (Enter), initial provider filter,
#    then 5 choices (main + 4 tiers) update all 11 roles!
h5="$work/home5"
# Prompts in interactive mode when defaults are unavailable & >25 models:
#   1. mode [t]: "" (accepts default 't')
#   2. initial filter: "copilot" (1=haiku, 2=opus, 3=sonnet)
#   3. main model: "3" (github-copilot/claude-sonnet-5.5)
#   4. fast tier: "1" (github-copilot/claude-haiku-5.5)
#   5. workhorse tier: "3#high" (github-copilot/claude-sonnet-5.5#high)
#   6. deep tier: "2#max" (github-copilot/claude-opus-5.5#max)
#   7. arbiter tier: "/google" -> "5" (google/gemini-5)
printf '\ncopilot\n3\n1\n3#high\n2#max\n/google\n5\n' |
	ESHU_INSTALL_INTERACTIVE=1 PATH="$b3:$PATH" HOME="$h5" "$kit/install.sh" --agents --global opencode >"$work/out5" 2>"$work/err5" || no "case 5 exited 0"
rg -q '^model: github-copilot/claude-haiku-5\.5$' "$h5/.config/opencode/agents/scan-eshu.md" &&
	rg -q '^model: github-copilot/claude-sonnet-5\.5#high$' "$h5/.config/opencode/agents/develop-eshu.md" &&
	rg -q '^model: github-copilot/claude-sonnet-5\.5#high$' "$h5/.config/opencode/agents/review-eshu.md" &&
	rg -q '^model: github-copilot/claude-opus-5\.5#max$' "$h5/.config/opencode/agents/develop-eshu-deep.md" &&
	rg -q '^model: github-copilot/claude-opus-5\.5#max$' "$h5/.config/opencode/agents/review-adversarial.md" &&
	rg -q '^model: google/gemini-5$' "$h5/.config/opencode/agents/arbiter-eshu.md" &&
	rg -q '"model": "github-copilot/claude-sonnet-5\.5"' "$h5/.config/opencode/opencode.jsonc" &&
	ok "interactive tier mode sets main + all 4 tiers across all 11 roles" ||
	no "interactive tier mode sets main + all 4 tiers across all 11 roles"

# 6. Interactive mixed-tier preservation: if two workhorse roles have distinct
#    custom models, pressing Enter on workhorse in tier mode preserves both.
sed -i.bak 's/^model: .*/model: github-copilot\/claude-haiku-5.5/' "$h5/.config/opencode/agents/review-eshu.md"
rm -f "$h5/.config/opencode/agents/review-eshu.md.bak"
python3 -c '
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
d = json.loads(p.read_text())
d["agents"]["review-eshu"]["model"] = "github-copilot/claude-haiku-5.5"
p.write_text(json.dumps(d, indent=2) + "\n")
' "$h5/.config/opencode/opencode.jsonc"
# Enter tier mode ("t"), skip filter (""), Enter on main, fast, workhorse, deep, arbiter.
printf 't\n\n\n\n\n\n\n' |
	ESHU_INSTALL_INTERACTIVE=1 PATH="$b3:$PATH" HOME="$h5" "$kit/install.sh" --agents --global opencode >"$work/out6" 2>"$work/err6" || no "case 6 exited 0"
rg -q '^model: github-copilot/claude-sonnet-5\.5#high$' "$h5/.config/opencode/agents/develop-eshu.md" &&
	rg -q '^model: github-copilot/claude-haiku-5\.5$' "$h5/.config/opencode/agents/review-eshu.md" &&
	ok "interactive tier mode Enter preserves distinct per-role models in a mixed tier" ||
	no "interactive tier mode Enter preserves distinct per-role models in a mixed tier"

# 7. Interactive keep mode (default when all defaults are available) + typo guard:
#    In interactive mode with live models, typing a typo warns and reprompts on 'n',
#    and accepts an unlisted model on 'y'.
h7="$work/home7"
# Small live catalog b1 (4 models); defaults unavailable -> choose 't',
# main: typo "github-copilot/claude-sonet-5.5" -> 'n' -> pick "3" (claude-sonnet-5.5),
# fast: custom "custom/my-fast" -> 'y', workhorse/deep/arbiter: "1","2","4".
printf 't\ngithub-copilot/claude-sonet-5.5\nn\n3\ncustom/my-fast\ny\n1\n2\n4\n' |
	ESHU_INSTALL_INTERACTIVE=1 PATH="$b1:$PATH" HOME="$h7" "$kit/install.sh" --agents --global opencode >"$work/out7" 2>"$work/err7" || no "case 7 exited 0"
rg -q 'not in opencode models' "$work/err7" &&
	rg -q '"model": "github-copilot/claude-sonnet-5\.5"' "$h7/.config/opencode/opencode.jsonc" &&
	rg -q '^model: custom/my-fast$' "$h7/.config/opencode/agents/scan-eshu.md" &&
	ok "interactive typo guard reprompts on N and allows explicit custom model on Y" ||
	no "interactive typo guard reprompts on N and allows explicit custom model on Y"

# 8. Re-run with all installed models available defaults to 'k' (keep) in interactive mode.
printf '\n' |
	ESHU_INSTALL_INTERACTIVE=1 PATH="$b2:$PATH" HOME="$h2" "$kit/install.sh" --agents --global opencode >"$work/out8" 2>"$work/err8" || no "case 8 exited 0"
rg -q '\[k\]:' "$work/err8" &&
	rg -q '^model: deepseek/deepseek-flash#low$' "$h2/.config/opencode/agents/scan-eshu.md" &&
	ok "interactive mode defaults to keep (k) when existing models are available" ||
	no "interactive mode defaults to keep (k) when existing models are available"

# 9. Codex discovery from ~/.codex/models_cache.json + numbered tier selection.
h9="$work/home9"
mkdir -p "$h9/.codex"
cat >"$h9/.codex/models_cache.json" <<'JSON'
{
  "models": [
    {"slug": "gpt-hidden", "visibility": "hide"},
    {"slug": "gpt-6-luna", "visibility": "list"},
    {"slug": "gpt-6-custom-pro", "visibility": "list"}
  ]
}
JSON
# Interactive tier mode: defaults include gpt-6-sol/gpt-6-astra which are not in cache -> defaults to 't'.
# Pick fast=1 (gpt-6-luna), workhorse=2 (gpt-6-custom-pro), deep=2, arbiter=2.
printf '\n1\n2\n2\n2\n' |
	ESHU_INSTALL_INTERACTIVE=1 HOME="$h9" "$kit/install.sh" --agents --global codex >"$work/out9" 2>"$work/err9" || no "case 9 exited 0"
rg -q '1\) gpt-6-luna' "$work/err9" && rg -q '2\) gpt-6-custom-pro' "$work/err9" &&
	ok "codex discovers visible models from models_cache.json" || no "codex discovers visible models from models_cache.json"
rg -q '^model = "gpt-6-luna"$' "$h9/.codex/agents/scan-eshu.toml" &&
	rg -q '^model = "gpt-6-custom-pro"$' "$h9/.codex/agents/develop-eshu.toml" &&
	ok "codex interactive tier mode writes selected models to toml agents" ||
	no "codex interactive tier mode writes selected models to toml agents"

# 10. Claude, Agy, Muse, and Cursor display numbered options and accept numbered picks.
h10="$work/home10"
# Claude aliases: 1) haiku, 2) sonnet, 3) opus, 4) fable, 5) inherit (from roles.json + inherit).
printf 't\n1\n2\n3\n4\n' |
	ESHU_INSTALL_INTERACTIVE=1 HOME="$h10" "$kit/install.sh" --agents --global claude >"$work/out10" 2>"$work/err10" || no "case 10a exited 0"
rg -q '1\) haiku' "$work/err10" && rg -q '5\) inherit' "$work/err10" &&
	rg -q '^model: sonnet$' "$h10/.claude/agents/develop-eshu.md" &&
	ok "claude lists aliases and applies numbered tier picks" || no "claude lists aliases and applies numbered tier picks"

printf 't\n1\n2\n3\n3\n' |
	ESHU_INSTALL_INTERACTIVE=1 HOME="$h10" "$kit/install.sh" --agents --global agy >"$work/out10b" 2>"$work/err10b" || no "case 10b exited 0"
rg -q '1\) flash' "$work/err10b" && rg -q '2\) inherit' "$work/err10b" && rg -q '3\) pro' "$work/err10b" &&
	rg -q '^model: pro$' "$h10/.gemini/config/agents/arbiter-eshu.md" &&
	ok "agy lists subagent tiers and applies numbered tier picks" || no "agy lists subagent tiers and applies numbered tier picks"

printf 't\n1\n2\n3\n3\n' |
	ESHU_INSTALL_INTERACTIVE=1 HOME="$h10" "$kit/install.sh" --agents --global muse >"$work/out10c" 2>"$work/err10c" || no "case 10c exited 0"
rg -q '1\) muse-ember-1\.0' "$work/err10c" &&
	rg -q '^model: muse-spark-1\.3$' "$h10/.config/muse/agents/develop-eshu.md" &&
	ok "muse lists kit models and applies numbered tier picks" || no "muse lists kit models and applies numbered tier picks"

# 10d. /all command + leading-zero selection ("08", no bash octal error) + interactive per-role mode ("r").
h10d="$work/home10d"
ans10d="r\n\n?\n/all\n08\n"
for _ in $(seq 1 "$role_count"); do ans10d="${ans10d}09\n"; done
# shellcheck disable=SC2059
printf "$ans10d" |
	ESHU_INSTALL_INTERACTIVE=1 PATH="$b3:$PATH" HOME="$h10d" "$kit/install.sh" --agents --global opencode >"$work/out10d" 2>"$work/err10d" || no "case 10d exited 0"
rg -q 'All models \(28\)' "$work/err10d" &&
	rg -q '"model": "amazon-bedrock/model-08"' "$h10d/.config/opencode/opencode.jsonc" &&
	rg -q '^model: amazon-bedrock/model-09$' "$h10d/.config/opencode/agents/scan-eshu.md" &&
	ok "interactive per-role mode supports ?, /all, and leading-zero numbers (08/09)" ||
	no "interactive per-role mode supports ?, /all, and leading-zero numbers (08/09)"

# 11. Real PTY smoke test (no ESHU_INSTALL_INTERACTIVE override): proves [ -t 0 ] triggers interactive menu.
h11="$work/home11"
python3 - "$kit" "$b1" "$h11" <<'PY'
import os, pty, select, subprocess, sys, time

kit, b1, home = sys.argv[1:4]
env = dict(os.environ)
env["HOME"] = home
env["PATH"] = b1 + ":" + env.get("PATH", "")
env.pop("ESHU_INSTALL_INTERACTIVE", None)

master, slave = pty.openpty()
proc = subprocess.Popen(
    ["bash", os.path.join(kit, "install.sh"), "--agents", "--global", "opencode"],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
)
os.close(slave)

buf = b""
answers = [b"\n", b"3\n", b"1\n", b"3#high\n", b"2#max\n", b"4\n"]
idx = 0
deadline = time.monotonic() + 15
while time.monotonic() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        if idx < len(answers) and buf.rstrip().endswith(b"]:"):
            os.write(master, answers[idx])
            idx += 1
            buf = b""
    elif proc.poll() is not None:
        break
os.close(master)
rc = proc.wait(timeout=5)
if rc != 0:
    sys.stderr.write(buf.decode("utf-8", errors="replace"))
    sys.exit(rc)
PY
rg -q '^model: github-copilot/claude-haiku-5\.5$' "$h11/.config/opencode/agents/scan-eshu.md" &&
	rg -q '^model: github-copilot/claude-sonnet-5\.5#high$' "$h11/.config/opencode/agents/develop-eshu.md" &&
	rg -q '^model: google/gemini-4-neon$' "$h11/.config/opencode/agents/arbiter-eshu.md" &&
	ok "real PTY triggers interactive tier selection without env overrides" ||
	no "real PTY triggers interactive tier selection without env overrides"

printf '\ninstall-models: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
