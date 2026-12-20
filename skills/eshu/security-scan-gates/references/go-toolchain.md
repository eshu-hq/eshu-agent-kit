# Go Toolchain Scanners

Scanner detail for `security-scan-gates`.

## Go 1.26: gosec and govulncheck both break on x/tools SSA

Both build an SSA representation via `golang.org/x/tools`, which breaks on
Go 1.26 generics. As of mid-2026 even the latest released x/tools and x/vuln
master still hit it.

- **govulncheck** default symbol mode panics
  (`ForEachElement called on type containing *types.TypeParam`). Fix: run
  `govulncheck -scan package ./...` — package mode resolves vulnerable imports
  without the SSA call graph, does not panic, and is strictly more conservative
  than symbol mode (it flags an imported vulnerable package even when no
  vulnerable symbol is called), so it never hides a vulnerability.
- **gosec** v2.22.0 lets the SSA panic abort the job; bump to >= v2.27.1, which
  recovers ("skipping SSA analysis"). BUT v2.27.1 then logs "package
  query/reducer has type errors" (its bundled go/types cannot fully load some
  Go 1.26 generics) and **exits non-zero even with zero findings**. Fix: run
  `gosec -no-fail -fmt=sarif -out gosec.sarif ./...` and gate on the finding
  count instead of gosec's exit code:
  `jq '[.runs[].results[]] | length' gosec.sarif` — any reported result fails
  the job; the benign type-check artifact (which carries no SARIF results) does
  not. gosec on Go 1.26 is slow (SSA recover per package): emit SARIF once (not
  a second text pass) and set `timeout-minutes: >= 30`.
- **Stdlib CVEs:** `govulncheck -scan package` and trivy report Go-1.26.0 stdlib
  CVEs. The toolchain is the fix: bump the `go` directive to a patched patch
  release (e.g. `go 1.26.4`); `setup-go` installs exactly what the `go`
  directive says via `go-version-file`. Changing the directive alone breaks CI
  in `eshu`; use the playbook below.

## Go patch toolchain bump playbook (`eshu` + satellites)

Worked example: tracking issue eshu#12487 (Go 1.26.11 -> 1.26.12, `x/net`
v0.62.0 -> v0.64.0), shipped as PR 1 (eshu#12495) and PR 2 (eshu#12501).
Placeholders: `<old>`, `<new>`, `<digest>`. Look digests up at bump time:
official tags are rebuilt, so a later lookup that differs from an existing pin
is expected, not a defect.

Why two PRs: every `ESHU_GO_IMAGE` consumer pins
`ghcr.io/eshu-hq/ci-mirror-golang@sha256:<digest>`, and that digest must exist in
GHCR first. Never put a consumer pin in PR 1.

### 0. Reproduce and pick the targets

From `go/` (CI's working directory), run `govulncheck -scan package ./...`, then
`scripts/ci/govulncheck-replace-recheck.sh go` from the repo root (the `replace`
re-check, as `security-scan.yml` does). CI skips the nested module, so also run
`(cd go/coreserve && govulncheck -scan package ./...)`. Match the govulncheck
version the failing run's log prints (`security-scan.yml` installs `@latest`).
The `ci-tools` image and `eshu-mcp`'s CI both pin v1.9.0; check other
satellites' workflows for their pin before assuming it. Take each advisory's
"Fixed in" version: stdlib -> the `go` directive, `golang.org/x/*`
-> a module bump. Done when the report names every target version.

### 1. PR 1: mirror pin only

```bash
ver=<new>
crane digest mirror.gcr.io/library/golang:${ver}-alpine
crane digest docker.io/library/golang:${ver}-alpine   # must be identical
crane manifest docker.io/library/golang:${ver}-alpine \
  | jq -r '.manifests[].platform | select(.architecture != "unknown") | .os + "/" + .architecture'
```

Pin the multi-arch **index** digest in `golang_digest` and the `publish_one
golang` source in `scripts/dev/publish-ci-image-mirrors.sh`, the table row in
`docs/internal/ci-service-image-mirrors.md`,
`scripts/dev/test-publish-ci-image-mirrors.sh`, and
`scripts/dev/fixtures/ci-image-mirror-crane-stub.sh` (eshu#12495 also added
`scripts/dev/test-ci-image-mirror-crane-stub.sh`). Run
`bash scripts/dev/test-publish-ci-image-mirrors.sh`. After merge, from the
reviewed 40-character `main` SHA:

```bash
gh workflow run docker-publish.yml --ref main \
  -f mode=ci-mirrors-publish -f expected_sha=<full-sha>
gh workflow run docker-publish.yml --ref main -f mode=ci-mirrors-verify-public
DOCKER_CONFIG="$(mktemp -d)" crane manifest \
  ghcr.io/eshu-hq/ci-mirror-golang@sha256:<digest> >/dev/null && echo ok
```

The `ci-mirror-golang` package is already public; no visibility change. Done when
both runs pass on `main` and the credential-free `crane manifest` succeeds.

### 2. PR 2: consumers (branch from `main` after step 1)

1. **Modules.** Set `go <new>` in `go/go.mod` and `go/coreserve/go.mod`, run
   `go get golang.org/x/net@<fixed>` and `go mod tidy` in both. Minimum version
   selection raises `x/crypto`, `x/mod`, `x/sys`, `x/text`, `x/tools`, `x/sync`
   and `x/term`; that is expected. `go/apilib/go.mod` (`go 1.26`) stays unless an
   advisory names it; `go/go.mod` replaces it with `./apilib`.
2. **Sweep from the repo root with `--hidden`.** `rg -l '<old>'` skips `.github/`
   and missed seven workflows in eshu#12501. Run `rg --hidden -g '!.git' -l '<old, dots escaped, ending \b>'` (for example
   `'1\.26\.11\b'`, so `1.26.1` cannot match `1.26.10`) and the same with `'<old-digest>'`.
   Leave historical records, such as the "added for Go 1.26.10" line in
   `docs/internal/ci-service-image-mirrors.md`.
   Expect `ESHU_GO_IMAGE` in workflows, `Dockerfile`, `docker/**/Dockerfile`,
   `go/cmd/*/Dockerfile.seed`, package READMEs with `GOTOOLCHAIN` examples,
   `specs/ci-images.v1.json` (the `golang` entry: `source`, `digest`,
   `source_records`), `specs/ci-gates.d`, and `scripts/verify-go-mutation.sh`.
   Leave strings that only illustrate a format (eshu#12501 kept the
   `plugin_gotoolchain` comment).
3. **ci-tools** (jobs run `GOTOOLCHAIN=local`, so they fail until the image has
   the new Go). In `scripts/ci/tools.Dockerfile` set `GO_VERSION` and both
   `go_sha` values:

   ```bash
   curl -fsSL 'https://go.dev/dl/?mode=json&include=all' | jq -r '.[]
     | select(.version == "go<new>") | .files[]
     | select(.os == "linux" and (.arch == "amd64" or .arch == "arm64") and .kind == "archive")
     | .arch + " " + .sha256'
   ```

   Also update the `go version` assertion in `scripts/ci/test-tools-image.sh` and
   the pinned inputs in `scripts/ci/tools.README.md`. Build with the recipe in
   that README (it stages `go.mod`, `go.sum` and `apilib/go.mod`; a build failing
   with apt exit 100 means a stale apt pin, refresh it) and run
   `bash scripts/ci/test-tools-image.sh <image>`. No committed workflow publishes
   `ci-tools` at `2d6bff996b`; eshu#12501 pushed a two-manifest index (amd64 +
   arm64) by hand as `ghcr.io/eshu-hq/ci-tools:go<new>-seed1`, building with the
   README's `BASE_IMAGE`. Publish before PR 2 merges (the image bakes PR 2's
   `go.mod`). Read the ledger values off the pushed index:

   ```bash
   img=ghcr.io/eshu-hq/ci-tools@sha256:<index>
   tmp="$(mktemp -d)"
   crane manifest "$img" | jq -r '.manifests[] | .platform.architecture + " " + .digest'
   for p in linux/amd64 linux/arm64; do
     arch="${p#linux/}"
     for f in packages downloads; do
       out="${tmp}/${arch}-${f}.tsv"
       docker run --rm --platform "$p" "$img" cat "/usr/local/share/ci-tools/${f}.tsv" > "$out"
       printf '%s %s %s %s\n' "$arch" "$f" "$(wc -l < "$out" | tr -d ' ')" "$(shasum -a 256 "$out" | awk '{print $1}')"
     done
   done
   ```

   The hash is `packages_sha256` / `downloads_sha256` and the line count is
   `apt_packages` / `downloads`. Then update `specs/ci-images.v1.json` `tools`
   (`digest`, `recipe_sha256` = `sha256sum scripts/ci/tools.Dockerfile`, per-platform
   `manifest_digest`, the counts, and the full 64-character hashes), the digest hardcoded in `scripts/ci/test-tools-workflow.py`,
   and every `container: ghcr.io/eshu-hq/ci-tools@sha256:` line
   (`rg --hidden -g '!.git' -n 'ci-tools@sha256:'`: `static-contract-gates`, `sdk-go`,
   `verify-ci-gate-registry`, `tagged-builds`). Done when
   `python3 -I scripts/ci/test-tools-workflow.py` passes.
4. **deadcode follows `x/tools`.** Move the version in `scripts/verify-go-deadcode.sh`
   (default and comment) and both installs in `.github/workflows/go-deadcode.yml`
   to the `x/tools` version in `go/go.mod`; the self-test requires all three to
   agree. Regenerate `specs/go-deadcode-baseline.v1.txt` from
   `bash scripts/verify-go-deadcode.sh --print-current`, run it twice and `cmp`
   the outputs, then run `bash scripts/test-verify-go-deadcode.sh` and
   `bash scripts/verify-go-deadcode.sh`.
5. **go-fuzz.** If `scripts/ci/run-go-fuzz.sh` carries a workaround for an
   upstream Go bug, check whether `<new>` contains the fix. eshu#12501 deleted
   the golang/go#82362 overlay (plus its trigger rows in
   `.github/workflows/go-fuzz.yml`, `specs/ci-pr-workflows.d/go-fuzz.yml`, and
   generated `docs/public/reference/ci-gates.md`); at `2d6bff996b` no overlay
   remains. Run `bash scripts/ci/test-run-go-fuzz.sh` either way (and
   `verify-ci-gates-registry.sh` below catches any stale trigger rows).
6. **gosec.** No version change; CI runs the pinned gosec binary via
   `scripts/precommit-go.sh gosec-all` (`security-scan.yml`) and gates on a
   zero SARIF result count (above). Slow Go 1.26 runs need `timeout-minutes: >= 30`.

Local proof before pushing PR 2: `govulncheck -scan package ./...` from `go/`
(done when it prints "No vulnerabilities found."), `bash scripts/test-ci-image-compose.sh`,
`bash scripts/ci/test-image-overrides.sh`, `bash scripts/verify-ci-gates-registry.sh`,
and `bash scripts/test-verify-scanner-digest-pins.sh`.

### 3. Satellites (`eshu-mcp`, `eshu-api`, collectors)

One small PR per repo, after the bump is known. Set `go <new>` in `go.mod`
(plus the `x/net` bump if an advisory names it) and re-pin the Dockerfile
`FROM golang:<new>-bookworm@sha256:<index-digest>` (`eshu-mcp`, `eshu-api`) or
`golang:<new>-alpine@sha256:<index-digest>` (collectors; these use the
`docker.io` digest, not the GHCR mirror). Use the **index** digest:

```bash
crane digest docker.io/library/golang:<new>-bookworm   # or -alpine
```

`eshu-mcp/Dockerfile` also documents a Docker Hub v2 `curl` lookup. Sweep with
`rg --hidden -g '!.git' -n 'golang:' Dockerfile* .github` (collector repos drift across
patch versions, so check each). Reproduce the satellite gate with
`go install golang.org/x/vuln/cmd/govulncheck@<pin>` (the version in that
repo's CI workflow; `eshu-mcp` uses v1.9.0) and `govulncheck -scan package ./...`
in the module root.


## Nancy

Nancy reads `go.sum`, so a `go` directive or dependency bump changes its
verdict. Reproduce with the pinned nancy version and the exact CI flags,
report the vulnerable module and version from its output, and fix by bumping
the module — the same EXACT-version meta-rule applies.
