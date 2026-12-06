# Releasing The SDK Modules

Covers tagging `sdk/go/collector` and `sdk/go/factschema` as independent Go [subdirectory modules](https://go.dev/ref/mod#vcs-branch) (`<module-dir>/vX.Y.Z`). For core Eshu releases (`vX.Y.Z` image/Helm/CLI), use the `release` skill.

## Who does this

Tagging is coordinator/maintainer-only: `proxy.golang.org` caches pushed module tags permanently. An executor preparing a release PR does **not** run `git tag` or `git push origin <tag>`; state the exact commands and versions in the PR description for a maintainer to run after merge.

## Preconditions before tagging

1. Release-worthy PR (CHANGELOG, schema, decode changes) is merged to `main`.
2. For `sdk/go/factschema`: `.github/workflows/factschema-diff.yml` is green on `main`, and local `bash scripts/verify-factschema-diff.sh -base-ref sdk/go/factschema/v<last>` passes (omit `-base-ref` before the first tag).
3. Top `[Unreleased]` section in `sdk/go/collector/CHANGELOG.md` and/or `sdk/go/factschema/CHANGELOG.md` is renamed to the target version + date.
4. `docs/public/extend/sdk-compatibility.md` includes a row for the new version combination (SDK module, core release, wire protocol, fixture-pack).

## Tag and verify

From a clean, fast-forwarded `main` checkout:

```bash
git fetch origin && git checkout main && git pull --ff-only
git rev-parse HEAD   # confirm exact commit

git tag sdk/go/collector/vX.Y.Z <sha>
git tag sdk/go/factschema/vX.Y.Z <sha>
git push origin sdk/go/collector/vX.Y.Z
git push origin sdk/go/factschema/vX.Y.Z
```

Verify fetchability through the public Go module proxy from an outside scratch module:

```bash
mkdir -p /tmp/eshu-sdk-proxy-check && cd /tmp/eshu-sdk-proxy-check
go mod init proxycheck
go get github.com/eshu-hq/eshu/sdk/go/collector@vX.Y.Z
go get github.com/eshu-hq/eshu/sdk/go/factschema@vX.Y.Z
```

## Versioning and after tagging

- Initial line: both modules start at `v0.1.0` (`v0.x` carries no minor compatibility guarantee). Promote to `v1.0.0` only after an out-of-tree consumer pins and upgrades across at least one release.
- After tagging: paste the `go get` output into the release announcement/issue, update `examples/collector-extensions/scorecard/go.mod` comment if recommended version changed, and confirm `docs/public/extend/sdk-compatibility.md` has the new row.
