#!/usr/bin/env bash
# T-17 — no registry preflight, and the build host keeps its disk in check.
#
# The old check probed $CI_REGISTRY/v2/ for the docker-distribution-api-version
# header, because a HTML-answering host only failed at the manifest PUT 20
# minutes later. Variant C removes the push from the pipeline by construction:
# without a push there is no registry to probe, so the preflight must be gone
# (a leftover probe would fail the job for a reason that no longer exists).
#
# The replacement invariant is retention: images pile up on the build host, so
# the pipeline asks for --keep, and the script must understand it.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
SCRIPT="$REPO_DIR/scripts/ci-build-local.sh"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }
[ -f "$SCRIPT" ] || { fail "no scripts/ci-build-local.sh"; finish; }

LIVE=$(grep -vE '^[[:space:]]*#' "$CI")

# 1. The registry preflight is gone from executable code.
if printf '%s\n' "$LIVE" | grep -q 'docker-distribution-api-version'; then
  fail "the registry preflight is still live — there is no push to preflight for"
else
  ok "no docker-distribution-api-version probe on live lines"
fi
if printf '%s\n' "$LIVE" | grep -q 'before_script'; then
  fail "before_script still present (preflight/login remnant)"
else
  ok "no before_script block"
fi

# 2. Retention is asked for by the pipeline.
if printf '%s\n' "$LIVE" | grep -qE '(^|[[:space:]])--keep[[:space:]]+[0-9]+'; then
  ok "--keep N is passed by the build job"
else
  fail "the build job must pass --keep N (retention on the build host)"
fi

# 3. ...and the script implements it: argument, usage, and a retention step.
grep -qE '^\s*--keep\)' "$SCRIPT" \
  && ok "ci-build-local.sh parses --keep" \
  || fail "ci-build-local.sh does not accept --keep"
grep -q -- '--keep <N>' "$SCRIPT" \
  && ok "--keep is documented in the usage header" \
  || fail "usage header does not document --keep"
grep -q 'retention' "$SCRIPT" \
  && ok "a retention step exists in the script" \
  || fail "no retention step in ci-build-local.sh"
grep -q 'docker rmi' "$SCRIPT" \
  && ok "retention removes old tags with docker rmi" \
  || fail "retention must remove old images (docker rmi)"

finish