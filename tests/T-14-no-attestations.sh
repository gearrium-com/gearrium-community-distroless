#!/usr/bin/env bash
# T-14 — distroless builds must not attach attestation manifests (spec #1).
#
# BuildKit adds provenance/SBOM attestations to the index by default. The local
# registry rejects such an index ("failed commit on ref ... unexpected status"),
# which failed an otherwise green build at the very last step. Provenance here
# is the build log plus the artefact sha256, so the flags stay off.
. "$(dirname "$0")/_lib.sh"

for f in scripts/ci-build-local.sh install-distroless.sh; do
  [ -f "$REPO_DIR/$f" ] || { fail "missing $f"; continue; }
  # Only buildx builds produce attestations; the plain `docker build` path does not.
  if grep -q 'buildx build' "$REPO_DIR/$f"; then
    grep -q -- '--provenance=false' "$REPO_DIR/$f" \
      && ok "$f: provenance disabled" || fail "$f: buildx build must pass --provenance=false"
    grep -q -- '--sbom=false' "$REPO_DIR/$f" \
      && ok "$f: sbom disabled" || fail "$f: buildx build must pass --sbom=false"
  fi
done

finish
