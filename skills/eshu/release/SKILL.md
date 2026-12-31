---
name: release
description: "Use when cutting an Eshu release: bumping deploy/helm/eshu/Chart.yaml, tagging vX.Y.Z or an eshu-sdk module (collector/vX.Y.Z, factschema/vX.Y.Z), and verifying the image, attestations, Helm OCI package, and GitHub Release."
---

# Eshu Release And Deployment Pipeline

Scope: this is the `eshu` layer of the kit. Relative `docs/` paths, `eshu-*` skill names (all renamed by now; see `skills/registry.md`), and eshu repo tooling (`scripts/`, `specs/`, `make`, `ci-gates`) resolve in the consuming repo checkout (see `skills/registry.md`).

Use this skill for release work that belongs in the open-source Eshu repository
and its public artifacts. Do not put non-public registry URLs, repository
names, company-specific org names, hostnames, IPs, or machine-local paths into
docs, commits, PRs, or reusable scripts.

## Repo Facts

| Attribute | Value |
| --- | --- |
| Repository | `eshu-hq/eshu` |
| Helm chart | `deploy/helm/eshu` |
| Docker image | `ghcr.io/eshu-hq/eshu` by default from `github.repository` |
| Helm OCI registry | `oci://ghcr.io/eshu-hq/charts` by default |
| CLI binaries | GitHub Releases from `v*` tags |

## Release Integrity

Treat releases as a chain of evidence:

1. Confirm the exact source commit.
2. Use a worktree or feature branch; never push directly to `main`.
3. Update `deploy/helm/eshu/Chart.yaml` intentionally:
   - `version` for Helm chart package changes.
   - `appVersion` for the Eshu application version, usually `vX.Y.Z`.
4. Run the smallest validation that proves the touched surface. Record it in
   [release-checklist.md](references/release-checklist.md) (prerequisites,
   artifacts, monitoring).
5. Push a branch and open a PR with a `publish`-shaped body.
6. Merge through the normal review path: a `code-review` verdict of
   P0=0, P1=0, P2-blocking=0 plus green CI on the pushed head.
7. Tag the intended commit with `vX.Y.Z` only after the release commit is known.
8. Verify GitHub Actions produced the intended image, chart, and binaries.
9. Validate any public rollout evidence that belongs in the repository.

Do not claim release completion until every public artifact points at the
intended version or digest.

## Open-Source Release Workflow

From a clean main checkout:

```bash
git worktree add ../eshu-release-vX.Y.Z -b chore/release-vX.Y.Z main
cd ../eshu-release-vX.Y.Z
```

Edit `deploy/helm/eshu/Chart.yaml`:

```yaml
version: X.Y.Z
appVersion: "vX.Y.Z"
```

Validate:

```bash
cd go
go test ./cmd/eshu/... -count=1
cd ..
helm lint deploy/helm/eshu
git diff --check
```

Commit and publish a PR with a body written via `publish` (Refs line, lead,
glance table), checked with `bash ../publish/scripts/check-shape.sh --pr --title "chore(release): prepare vX.Y.Z" release-body.md`
before capture:

```bash
git add deploy/helm/eshu/Chart.yaml
git commit -m "chore(release): prepare vX.Y.Z"
git push origin chore/release-vX.Y.Z
gh pr create --title "chore(release): prepare vX.Y.Z" --body-file release-body.md
```

After merge, a maintainer — or a session with explicit Lane 3 release
authorization — tags the exact release commit. Root tags are as permanent as
SDK tags, so an executor preparing a release PR states these commands rather
than pushing tags unprompted (`command-deny.sh` does not block tag pushes;
in `eshu-hq/eshu` the `ci-gates review-attest pre-push` hook enforces that an
agent-pushed tag points to a commit on `origin/main`, while other kit-pinned
repos rely on this skill and Lane 3 authorization alone):

```bash
git fetch origin
git checkout main
git pull --ff-only
git rev-parse HEAD
git tag vX.Y.Z
git push origin vX.Y.Z
```

The tag triggers:

- Docker publish through `.github/workflows/docker-publish.yml`.
- Sigstore cosign signing for the pushed Docker image digest.
- Build provenance and SPDX SBOM attestations for the pushed image digest.
- GitHub Release SBOM asset publishing for tag releases.
- Helm package push from `deploy/helm/eshu`.
- CLI binary release from `.github/workflows/build.yml` with
  `eshu-linux-x86_64` and `eshu-macos-arm64`.

## Helm-Only Change

Use this when Helm templates, `values.yaml`, or `values.schema.json` change but
the application version does not.

1. Bump only `deploy/helm/eshu/Chart.yaml` `version`.
2. Leave `appVersion` unchanged.
3. Run:

```bash
helm lint deploy/helm/eshu
git diff --check
```

Open a PR from a branch or worktree. Do not push directly to `main`.

## SDK Module Release (`eshu-sdk/collector`, `eshu-sdk/factschema`)

The core release flow above tags the `eshu-hq/eshu` repository root (`vX.Y.Z`)
for the Docker image, Helm chart, and CLI binaries (while satellite runtimes
`eshu-api`, `eshu-mcp`, and `eshu-collector-*` release from their own
repositories). `eshu-sdk/collector` and `eshu-sdk/factschema` live in the
independent `eshu-hq/eshu-sdk` repository as public Go subdirectory modules,
each tagged independently with `<module>/vX.Y.Z` (`collector/v0.1.0`,
`factschema/v0.1.0`, ...), never a bare `vX.Y.Z`. See `RELEASING.md` (kit
mirror: `docs/eshu/RELEASING.md`) for the full preconditions, exact tag
commands, the proxy-fetch verification, and the initial-version reasoning; the
summary:

1. Land the release-worthy change in `eshu-hq/eshu-sdk` with an updated
   `collector/CHANGELOG.md` or `factschema/CHANGELOG.md` entry
   (rename the Unreleased section to the chosen version) and a new row in
   `docs/public/extend/sdk-compatibility.md`.
2. For an `eshu-sdk/factschema` release, confirm
   `.github/workflows/factschema-diff.yml` is green — it is that module's
   `buf breaking` equivalent and catches an unbumped major.
3. After merge, from a clean fast-forwarded `eshu-hq/eshu-sdk` `main`:

   ```bash
   git tag collector/vX.Y.Z <sha>
   git tag factschema/vX.Y.Z <sha>
   git push origin collector/vX.Y.Z
   git push origin factschema/vX.Y.Z
   ```

4. Prove the tag is fetchable from a scratch module outside the repo
   (`go get github.com/eshu-hq/eshu-sdk/collector@vX.Y.Z` and
   `go get github.com/eshu-hq/eshu-sdk/factschema@vX.Y.Z` in a throwaway
   `go mod init`), and paste the resolved version in the release record.

This tagging step is outward-facing and permanent once pushed (the Go module
proxy caches it), so treat it as Lane 3 coordinator/maintainer-controlled the
same way root `vX.Y.Z` tags are: an executor preparing the release PR states
the exact commands and versions rather than running `git tag`/`git push origin
<tag>` unprompted. `command-deny.sh` does not block tag pushes; in
`eshu-hq/eshu` the `ci-gates review-attest pre-push` hook permits an agent tag
push only for a commit on `origin/main`, while other kit-pinned repos have no
tag-push hook and rely on this skill and Lane 3 release authorization alone.

## Verification Checklist

Report concrete evidence:

- source commit SHA
- release tag
- `deploy/helm/eshu/Chart.yaml` `version` and `appVersion`
- Docker image tag and digest
- cosign verification result for the Docker image tag or digest
- provenance attestation verification result
- SPDX SBOM attestation verification result
- GitHub Release SBOM asset name for tag releases
- Helm chart OCI location and version
- CLI release artifact names
- public rollout health checks, dashboards, logs, or sync state when applicable

For release image verification:

```bash
TAG=vX.Y.Z
IMAGE="ghcr.io/eshu-hq/eshu:${TAG}"
REPO=eshu-hq/eshu
WORKFLOW_IDENTITY="https://github.com/eshu-hq/eshu/.github/workflows/docker-publish.yml@refs/tags/${TAG}"

cosign verify "${IMAGE}" \
  --certificate-identity "${WORKFLOW_IDENTITY}" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"

gh attestation verify "oci://${IMAGE}" -R "${REPO}"

gh attestation verify "oci://${IMAGE}" \
  -R "${REPO}" \
  --predicate-type https://spdx.dev/Document/v2.3
```

## Gotchas

- `appVersion` carries the Eshu application version; chart `version` tracks
  Helm packaging.
- GitHub Actions build Docker metadata from `github.repository`, so confirm the
  repository owner before quoting GHCR locations.
- Tag builds produce release binaries; branch pushes do not create a GitHub
  Release.
- Keep non-public deployment procedures in their own restricted repositories or
  user-local notes, not in this open-source repository.

## Failure And Recovery

- **Pre-tag validation failure (`helm lint`, `go test`, or `factschema-diff.yml`):** fix the chart, binary tests, or schema version bump in a follow-up PR and merge to `main` before tagging; never tag a red commit.
- **Image signing or attestation verification failure:** inspect `.github/workflows/docker-publish.yml` for the tag run and confirm `github.repository` and `WORKFLOW_IDENTITY` match the pushed tag; do not claim release completion until `cosign verify` and `gh attestation verify` exit 0.
- **Faulty artifact after a tag is pushed:** root `vX.Y.Z` and `eshu-sdk` `<module>/vX.Y.Z` tags are permanent (and cached by Go module proxies); never delete or re-point a published tag—land the fix on `main` and cut the next patch version (`vX.Y.(Z+1)`).
