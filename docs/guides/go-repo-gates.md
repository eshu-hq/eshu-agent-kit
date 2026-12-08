# Go repo gates

One step adopts the shared Layer 1-2 baseline (`govet`, `staticcheck`,
`unused`, `errcheck`, `exhaustive`, `wrapcheck`, `depguard`, `nolintlint`,
plus a dead-code check) in any `eshu-hq` Go repository. The starter lives in
[templates/go-repo-gates/](../../templates/go-repo-gates/) and mirrors the
[`go/.golangci.yml`](https://github.com/eshu-hq/eshu/blob/main/go/.golangci.yml)
shape in `eshu-hq/eshu`.

## Steps

1. **Copy the template in.** The preset, the dead-code verifier, and the
   pre-push scaffold land in their conventional spots:
   ```sh
   kit=/path/to/eshu-agent-kit
   repo=/path/to/repo
   cp "${kit}/templates/go-repo-gates/.golangci.yml" "${repo}/.golangci.yml"
   cp "${kit}/templates/go-repo-gates/scripts/verify-go-deadcode.sh" "${repo}/scripts/verify-go-deadcode.sh"
   cp "${kit}/templates/go-repo-gates/pre-push.sh" "${repo}/.git/hooks/pre-push"
   chmod +x "${repo}/scripts/verify-go-deadcode.sh" "${repo}/.git/hooks/pre-push"
   ```
   Done when `ls "${repo}/.golangci.yml" "${repo}/scripts/verify-go-deadcode.sh"`
   lists both files.
2. **Set the module path.** The starter marks repo-specific package globs
   with a `MODULE` placeholder (the `depguard` rule and the `wrapcheck`
   ignore globs). Replace it with the repo's module path:
   ```sh
   rg -n MODULE "${repo}/.golangci.yml"
   sed -i "s|MODULE|github.com/eshu-hq/<repo>|g" "${repo}/.golangci.yml"
   ```
   Done when `rg -c MODULE "${repo}/.golangci.yml"` prints `0`.
3. **Run the gates.** Install a golangci-lint v2 binary and the dead-code
   analyzer, then run the same sequence the pre-push hook runs:
   ```sh
   go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.12.2
   go install golang.org/x/tools/cmd/deadcode@v0.53.0
   test -z "$(gofmt -l .)" && go vet ./... && golangci-lint run ./...
   bash scripts/verify-go-deadcode.sh
   ```
   Done when every command exits 0.

## Customize it

- **Own layer boundaries.** The starter ships one generic `depguard` rule
  (`internal-no-cmd`): add the repo's own rules beside it the way `eshu`
  core's `query-no-graph-driver` and `parser-no-storage-or-query` rules do,
  keeping each rule at zero violations so the gate ratchets on new drift.
- **Enum scope.** `exhaustive` treats a `default` case as exhaustive; add
  package-level ignores only for switches over third-party string-keyed maps
  reviewed as not-a-closed-enum.
- **Top-of-stack errors.** `wrapcheck` ignores `cmd/*` entry points (they
  report to the operator); keep parser-style thin shims ignored only with a
  comment naming the review that allows it.
- **Test files.** The starter excludes `*_test.go` from `wrapcheck` and
  `exhaustive`; extend the exclusion list only for linters the repo has
  measured as noisy on fixtures, never to silence a real finding.

## Verify the template itself

```sh
bash scripts/tests/test-go-repo-gates-template.sh
```

The suite checks the starter YAML parses, the enabled set still matches the
documented eight linters, every template script passes `bash -n` (plus
`shellcheck`, when installed), and a real `golangci-lint run` loads the
starter config on a probe module (skipped when `golangci-lint` is absent).
