#!/usr/bin/env bash
# T-17 — the build job must verify it talks to a real Docker registry (spec #1).
#
# A host that answers /v2/ with an HTML page is not a registry; the failure only
# surfaces as a 404 on the manifest PUT at the very end of a ~20-minute build.
# The job checks the docker-distribution-api-version header up front.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }

grep -q 'docker-distribution-api-version' "$CI" \
  && ok "build job checks the Docker registry API header" \
  || fail "build job must verify /v2/ before building"

awk '/before_script:/,/docker login/' "$CI" | grep -q 'docker-distribution-api-version' \
  && ok "the check runs before the build (before_script)" \
  || fail "the registry check must run in before_script, not after the build"

finish
