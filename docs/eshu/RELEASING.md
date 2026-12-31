# Releasing The SDK Modules

Covers tagging `eshu-sdk/collector` and `eshu-sdk/factschema` in the independent `eshu-hq/eshu-sdk` repository as Go [subdirectory modules](https://go.dev/ref/mod#vcs-branch) (`collector/vX.Y.Z` and `factschema/vX.Y.Z`). For core Eshu releases (`vX.Y.Z` image/Helm/CLI), use the `release` skill.

## Who does this

Tagging is coordinator/maintainer-only: `proxy.golang.org` caches pushed module tags permanently. An executor preparing a release PR does **not** run `git tag` or `git push origin <tag>`; state the exact commands and versions in the PR description for a maintainer to run after merge.

## Preconditions before tagging

1. Release-worthy PR (CHANGELOG, schema, decode changes) is merged to `main`.
2. For `eshu-sdk/factschema`: `.github/workflows/factschema-diff.yml` is green on `main`, and local `bash scripts/verify-factschema-diff.sh -base-ref factschema/v<last>` passes (omit `-base-ref` before the first tag).
3. Top `[Unreleased]` section in `collector/CHANGELOG.md` and/or `factschema/CHANGELOG.md` (in `eshu-hq/eshu-sdk`) is renamed to the target version + date.
4. `docs/public/extend/sdk-compatibility.md` includes a row for the new version combination (SDK module, core release, wire protocol, fixture-pack).

## Tag and verify

From a clean, fast-forwarded `eshu-hq/eshu-sdk` `main` checkout:

```bash
git fetch origin && git checkout main && git pull --ff-only
git rev-parse HEAD   # confirm exact commit

git tag collector/vX.Y.Z <sha>
git tag factschema/vX.Y.Z <sha>
git push origin collector/vX.Y.Z
git push origin factschema/vX.Y.Z
```

Verify fetchability through the public Go module proxy from an outside scratch module:

```bash
mkdir -p /tmp/eshu-sdk-proxy-check && cd /tmp/eshu-sdk-proxy-check
go mod init proxycheck
go get github.com/eshu-hq/eshu-sdk/collector@vX.Y.Z
go get github.com/eshu-hq/eshu-sdk/factschema@vX.Y.Z
```

## Versioning and after tagging

- Initial line: both modules start at `v0.1.0` (`v0.x` carries no minor compatibility guarantee). Promote to `v1.0.0` only after an out-of-tree consumer pins and upgrades across at least one release.
- After tagging: paste the `go get` output into the release announcement/issue, update `examples/collector-extensions/scorecard/go.mod` comment if recommended version changed, and confirm `docs/public/extend/sdk-compatibility.md` has the new row.
