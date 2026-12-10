#!/usr/bin/env bash
# T-15 — the GitLab pipeline distributes nothing: no push, no registry host.
#
# Variant C (owner decision on oc/gearrium-distroless#1): the internal GitLab
# pipeline is a quality gate — static + build + smoke. It does not push to a
# registry, so it must not carry push machinery either: no --push, no docker
# login, and no registry host in --image. The image is built under a local name
# and stays on the runner. Public distribution is GHCR via GitHub Actions.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }

# Comments may explain the history; only executable lines are the contract.
LIVE=$(grep -vE '^[[:space:]]*#' "$CI")

# 1. No push flag is passed to the build script.
if printf '%s\n' "$LIVE" | grep -qE '(^|[[:space:]])--push([[:space:]]|$)'; then
  fail "the GitLab build must not pass --push"
else
  ok "no --push on any live line"
fi

# 2. No registry authentication: a login without a push target is dead weight
#    (and a credential exposed for nothing).
if printf '%s\n' "$LIVE" | grep -q 'docker login'; then
  fail "docker login is pointless without a push — remove it"
else
  ok "no docker login"
fi

# 3. --image must not be composed from the CI registry variables.
if printf '%s\n' "$LIVE" | grep -q 'CI_REGISTRY'; then
  fail "CI_REGISTRY* still referenced on a live line"
else
  ok "no CI_REGISTRY* on live lines"
fi

# 4. The image reference must be a local one: no registry host (a name with a
#    dot or a port colon in its first path component is a registry).
IMG=$(printf '%s\n' "$LIVE" | sed -n 's/.*--image "\([^"]*\)".*/\1/p' | head -n1)
if [ -z "$IMG" ]; then
  fail "no --image found on a live line"
else
  first=${IMG%%/*}
  if printf '%s' "$first" | grep -qE '[.:]|^localhost$'; then
    fail "--image '$IMG' names a registry host; a local name (e.g. local/gearrium-distroless) is required"
  else
    ok "--image '$IMG' is a local name, not a registry reference"
  fi
fi

# 5. The pipeline must still build and smoke: dropping the push must not turn
#    the gate into a no-op.
printf '%s\n' "$LIVE" | grep -q -- '--smoke' && ok "the build still runs the stack smoke" \
  || fail "the build stage must keep --smoke (build-only proves little)"

finish