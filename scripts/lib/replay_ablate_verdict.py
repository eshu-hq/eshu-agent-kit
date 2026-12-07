#!/usr/bin/env python3
"""Blinded diff stripping and cross-family median verdicts for ablate (#186).

strip removes full-length SHAs anywhere plus abbreviated SHAs in index/commit
identifier lines, blinds condition names (single-char names only as
uppercase whole-word tokens so lowercase prose survives, with per-name
replacement counts recorded in the seal), applies zero-context (-U0) diffs
with redacted context for registry/index files, and shuffles blinded diffs
behind a seal. Operator --redact globs extend (never replace) the default
registry redaction and the seal records the effective list; a pair whose
blinded diff is empty (identical conditions) fails strip outright.
decide refuses same-family judging, scores each blinded diff via --judge-cmd
over --judge-repeats, and reports per-condition median fwd/rev deltas against
the pre-registered --threshold with a prune-safe recommendation.
"""
import fnmatch
import getopt
import json
import os
import random
import re
import statistics
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from replay_ablate import (  # noqa: E402
    COMMIT_SHA_RE, DEFAULT_REDACT, FAMILIES, FULL_SHA_RE, INDEX_SHA_RE,
    _git, _load_json, _resolve_cmd, _write_json, fail,
)


def _blind_text(text, names):
    """Strip SHAs and condition names; return (text, counts, unscrubbed).

    Single-character names are blinded only as uppercase whole-word tokens
    (A/B/C as used by the canonical fixtures) so lowercase prose ("a") is
    never mangled; anything else single-char lands in unscrubbed honestly.
    """
    text = FULL_SHA_RE.sub("<sha>", text)
    text = INDEX_SHA_RE.sub(
        lambda m: "index <sha>..<sha>" + (m.group(1) or ""), text)
    text = COMMIT_SHA_RE.sub("commit <sha>", text)
    counts, unscrubbed = {}, []
    for name in names:
        if len(name) >= 2 or (len(name) == 1 and name.isupper()):
            text, n = re.subn(r"\b%s\b" % re.escape(name), "<cond>", text)
            counts[name] = counts.get(name, 0) + n
        elif name not in unscrubbed:
            unscrubbed.append(name)
            counts.setdefault(name, 0)
    if FULL_SHA_RE.search(text):
        fail("unblinded SHA remains after stripping")
    if re.search(r"(?m)^index [0-9a-f]", text):
        fail("unblinded short SHA remains in index line after stripping")
    return text, counts, unscrubbed


def _redact_block(header_path, lines, redact):
    if not any(fnmatch.fnmatch(header_path, pat)
               or fnmatch.fnmatch(os.path.basename(header_path), pat)
               for pat in redact):
        return lines
    kept, plus, minus = [], 0, 0
    for line in lines:
        if line.startswith(("diff ", "--- ", "+++ ", "index ")):
            kept.append(line)
        elif line.startswith("+"):
            plus += 1
        elif line.startswith("-"):
            minus += 1
    kept.append("... <redacted: +%d -%d> ...\n" % (plus, minus))
    return kept


def _blind_diff(repo, sha_a, sha_b, names, context, redact):
    raw = _git(repo, "diff", "--no-color", "--no-ext-diff", "-U%d" % context,
               sha_a, sha_b, "--")
    blocks, header, body = [], None, []
    for line in raw.splitlines(keepends=True):
        if line.startswith("diff --git "):
            if header is not None:
                path = header.split(" b/", 1)[-1].strip().strip('"')
                blocks.extend(_redact_block(path, [header] + body, redact))
            header, body = line, []
        elif header is None:
            blocks.append(line)
        else:
            body.append(line)
    if header is not None:
        path = header.split(" b/", 1)[-1].strip().strip('"')
        blocks.extend(_redact_block(path, [header] + body, redact))
    return _blind_text("".join(blocks), names)


def _merge_counts(total, counts):
    for name, n in counts.items():
        total[name] = total.get(name, 0) + n
    return total


def cmd_strip(args):
    try:
        opts, _ = getopt.getopt(args, "", [
            "repo=", "manifest=", "ref=", "context=", "redact=",
            "out=", "seal=", "help",
        ])
    except getopt.GetoptError as exc:
        fail(str(exc), 2)
    repo = manifest_path = ref = out = seal_path = ""
    context, redact = 0, []
    for key, val in opts:
        if key == "--repo":
            repo = val
        elif key == "--manifest":
            manifest_path = val
        elif key == "--ref":
            ref = val
        elif key == "--context":
            try:
                context = int(val)
            except ValueError:
                fail("--context must be an integer", 2)
        elif key == "--redact":
            redact.append(val)
        elif key == "--out":
            out = val
        elif key == "--seal":
            seal_path = val
        elif key == "--help":
            print("strip: blinded -U0/redacted shuffled diff package + seal.\n"
                  "Options: --repo PATH --manifest FILE [--ref NAME]\n"
                  "         [--context N] [--redact GLOB ...] --out PKG --seal SEAL")
            return
    if not repo or not manifest_path or not out or not seal_path:
        fail("strip needs --repo, --manifest, --out, and --seal", 2)
    if context < 0:
        fail("--context must be >= 0", 2)
    # Operator globs extend the default registry redaction (deduped); the
    # seal below records the effective list.
    redact = list(DEFAULT_REDACT) + [g for g in redact if g not in DEFAULT_REDACT]
    manifest = _load_json(manifest_path)
    conds = manifest.get("conditions") or []
    if len(conds) < 2:
        fail("manifest needs at least 2 conditions")
    names = [c["name"] for c in conds]
    ref = ref or manifest.get("ref") or names[0]
    if ref not in names:
        fail("unknown --ref %r (expected one of %s)" % (ref, ", ".join(names)), 2)
    by_name = {c["name"]: c for c in conds}
    pairs, scrub_counts, unscrubbed = [], {}, []
    for name in names:
        if name == ref:
            continue
        for src, dst in ((ref, name), (name, ref)):
            text, counts, missed = _blind_diff(
                repo, by_name[src]["sha"], by_name[dst]["sha"], names,
                context, redact)
            if not text.strip():
                fail("blinded diff %s->%s is empty (conditions %s and %s "
                     "have identical content)" % (src, dst, src, dst))
            pairs.append((src, dst, text))
            _merge_counts(scrub_counts, counts)
            for missed_name in missed:
                if missed_name not in unscrubbed:
                    unscrubbed.append(missed_name)
    order = list(range(len(pairs)))
    random.Random().shuffle(order)
    pkg, seal_pairs = [], {}
    for blind_idx, src_idx in enumerate(order):
        qid = "q%d" % blind_idx
        src, dst, text = pairs[src_idx]
        pkg.append({"blind_id": qid, "text": text})
        seal_pairs[qid] = {"from": src, "to": dst}
    scrubbed = sorted(n for n in names if n not in unscrubbed)
    seal = {"version": 1, "ref": ref, "context": context, "redact": redact,
            "scrubbed_names": scrubbed,
            "scrub_counts": {n: scrub_counts.get(n, 0) for n in names},
            "unscrubbed_names": sorted(unscrubbed),
            "conditions": {c["name"]: {"rank": c.get("rank", 0), "sha": c["sha"]}
                           for c in conds},
            "pairs": seal_pairs}
    _write_json(out, pkg)
    _write_json(seal_path, seal)
    print("strip: %d blinded diffs (ref %s, -U%d) -> %s" % (len(pkg), ref, context, out))


def _score_item(judge_cmd, item, timeout):
    try:
        proc = subprocess.run([judge_cmd], input=json.dumps(item),
                              capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        fail("judge command timed out after %d seconds" % timeout)
    if proc.returncode != 0:
        fail("judge command failed: %s" % proc.stderr.strip()[-300:])
    try:
        data = json.loads(proc.stdout)
    except ValueError as exc:
        fail("judge command printed no JSON: %s" % exc)
    score = data.get("score")
    if isinstance(score, bool) or not isinstance(score, (int, float)):
        fail("judge command must print a numeric score (got %r)" % score)
    if not 0 <= score <= 5:
        fail("judge score out of range 0-5 (got %r)" % score)
    return float(score)


def cmd_decide(args):
    try:
        opts, _ = getopt.getopt(args, "", [
            "pkg=", "seal=", "exec-family=", "judge-family=", "judge-cmd=",
            "ref=", "threshold=", "judge-repeats=", "timeout=", "out=", "help",
        ])
    except getopt.GetoptError as exc:
        fail(str(exc), 2)
    pkg_path = seal_path = exec_family = judge_family = judge_cmd = ""
    ref = out = ""
    threshold = None
    repeats, timeout = 1, 180
    for key, val in opts:
        if key == "--pkg":
            pkg_path = val
        elif key == "--seal":
            seal_path = val
        elif key == "--exec-family":
            exec_family = val.strip().lower()
        elif key == "--judge-family":
            judge_family = val.strip().lower()
        elif key == "--judge-cmd":
            judge_cmd = val
        elif key == "--ref":
            ref = val
        elif key == "--threshold":
            try:
                threshold = float(val)
            except ValueError:
                fail("--threshold must be a number", 2)
        elif key == "--judge-repeats":
            try:
                repeats = int(val)
            except ValueError:
                fail("--judge-repeats must be an integer", 2)
        elif key == "--timeout":
            try:
                timeout = int(val)
            except ValueError:
                fail("--timeout must be an integer", 2)
        elif key == "--out":
            out = val
        elif key == "--help":
            print("decide: cross-family median-delta prune verdict.\n"
                  "Options: --pkg FILE --seal FILE --exec-family FAMILY\n"
                  "         --judge-family FAMILY --judge-cmd CMD --ref NAME\n"
                  "         --threshold FLOAT --judge-repeats N\n"
                  "         [--timeout SECS] --out FILE\n"
                  "Each --judge-cmd call is bounded by --timeout seconds\n"
                  "(default 180, honored exactly as given).")
            return
    if not pkg_path or not seal_path or not judge_cmd or not out:
        fail("decide needs --pkg, --seal, --judge-cmd, and --out", 2)
    for label, fam in (("exec", exec_family), ("judge", judge_family)):
        if fam not in FAMILIES:
            fail("unsupported --%s-family %r (expected %s)" % (
                label, fam, "|".join(FAMILIES)), 2)
    if exec_family == judge_family:
        fail("cross-family judging requires --judge-family != --exec-family "
             "(both %r)" % exec_family, 2)
    if threshold is None:
        fail("decide needs --threshold (pre-register before judging)", 2)
    if repeats < 1:
        fail("--judge-repeats must be >= 1", 2)
    if timeout < 1:
        fail("--timeout must be >= 1", 2)
    judge_cmd = _resolve_cmd("judge command", judge_cmd)
    pkg = _load_json(pkg_path)
    seal = _load_json(seal_path)
    ref = ref or seal.get("ref")
    ranks = seal.get("conditions") or {}
    names = sorted(ranks)
    if ref not in names:
        fail("unknown --ref %r (seal covers %s)" % (ref, ", ".join(names)), 2)
    by_id = {i.get("blind_id"): i for i in pkg if isinstance(i, dict)}
    results = {}
    for name in names:
        if name == ref:
            continue
        want = {}
        for qid, pair in (seal.get("pairs") or {}).items():
            if not isinstance(pair, dict):
                continue
            if pair.get("from") == ref and pair.get("to") == name:
                want["fwd"] = qid
            elif pair.get("from") == name and pair.get("to") == ref:
                want["rev"] = qid
        if set(want) != {"fwd", "rev"}:
            fail("seal is missing fwd/rev diffs for condition %r" % name)
        if any(qid not in by_id for qid in want.values()):
            fail("package is missing sealed blind ids for condition %r" % name)
        scored = {}
        for direction, qid in want.items():
            reps = []
            for rep in range(repeats):
                os.environ["REPLAY_ABLATE_JUDGE_REPEAT"] = str(rep)
                try:
                    reps.append(_score_item(judge_cmd, by_id[qid], timeout))
                finally:
                    del os.environ["REPLAY_ABLATE_JUDGE_REPEAT"]
            scored[direction] = reps
        med_fwd = round(statistics.median(scored["fwd"]), 3)
        med_rev = round(statistics.median(scored["rev"]), 3)
        delta = round(med_fwd - med_rev, 3)
        results[name] = {
            "median_fwd": med_fwd, "median_rev": med_rev, "delta": delta,
            "verdict": "prune-safe" if delta >= threshold else "regressed",
            "fwd_scores": scored["fwd"], "rev_scores": scored["rev"],
        }
    safe = [n for n, r in results.items() if r["verdict"] == "prune-safe"]
    recommendation = min(safe, key=lambda n: (-ranks[n].get("rank", 0), n)) \
        if safe else None
    verdict = {"version": 1, "ref": ref, "threshold": threshold,
               "exec_family": exec_family, "judge_family": judge_family,
               "judge_repeats": repeats, "conditions": results,
               "recommendation": recommendation}
    _write_json(out, verdict)
    lines = ["decide: ref=%s threshold=%+.2f (%s->%s, %dx)" % (
        ref, threshold, exec_family, judge_family, repeats)]
    for name in sorted(results):
        lines.append("  %s: fwd=%.2f rev=%.2f delta=%+.2f %s" % (
            name, results[name]["median_fwd"], results[name]["median_rev"],
            results[name]["delta"], results[name]["verdict"]))
    lines.append("recommendation: %s" % (recommendation or "none (all regressed)"))
    print("\n".join(lines))
