# Releasing a Gearrium Community image

This document is the operator half of the release process: what a maintainer
does to turn a vendor Community bundle into tags users can pull. It is written
for the public repository, so it names no internal hosts or mirrors.

## 0. Prerequisites

- A vendor Community bundle: `codedocs-community-<sha>.tar` plus its `.sha256`.
- A machine with Docker (with `compose`), `bash`, `python3`, `curl`, `jq` and
  `openssl`.
- Registry credentials with push rights to the target package.

## 1. Validate the tree, not just the image

```bash
bash tests/run-all.sh
```

Static checks only. The stand-level suites (T-01, T-10) need Docker. A failure
here is cheaper than a failed build 20 minutes later.

## 2. Dry-run the build on the same script CI uses

```bash
scripts/ci-build-local.sh --tar release.tar --source-sha <sha256> \
  --image ghcr.io/<org>/<image> \
  --tags "ci-dryrun <version>-community latest-community" \
  --version <version> --smoke
```

Without `--push` nothing leaves the host: the tags are created locally and the
stack smoke runs on a spare port. This is the same code path the workflow
executes, so a green dry run and a green CI run mean the same thing.

The build now ends with three image-level invariants, all of which must print
`ok`:

1. no `/bin/sh` inside the image;
2. `uid 65532` at runtime;
3. `docker/image-invariant.mjs` — no source maps, no `.env` files, no VCS data,
   no application sources anywhere under `/app`.

## 3. Publish

Push the change (or dispatch the workflow) with the artefact URL, its sha256 and
the version configured. Tags per release:

| Tag | Moves? | Meaning |
|---|---|---|
| `<short-sha>` | no | this build |
| `<version>-community` | per release | the release |
| `latest-community` | every release | newest community build |

A bare `latest` is never written: it belongs to the standard line, which this
repository does not build.

## 4. Verify what users will pull

```bash
docker manifest inspect ghcr.io/<org>/<image>:<version>-community
curl -s -o /dev/null -w '%{http_code}\n' -X POST \
  "http://127.0.0.1:3000/api/projects/1/builder-token"     # 404 = Community
```

Use exactly the image reference that `docker-compose.ghcr.yml` and the README
carry (`GEARRIUM_IMAGE_NAME` overrides the name); a mismatch is the one defect
that makes every `docker compose pull` fail with a 404.

## 5. Announce

State the version, the digest users can pin, and whether the release contains a
schema migration (pull-mode updates run migrations automatically and are not
reversible by downgrading a tag — users must back up first).

## 6. If something is wrong

Re-point `latest-community` at the previous immutable tag, publish a corrected
`<version>-community`, and say so. Do not delete tags users may already have
pinned.