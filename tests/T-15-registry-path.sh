#!/usr/bin/env bash
# T-15 — the GitLab pipeline must push to CI_REGISTRY, not CI_REGISTRY_IMAGE
# (spec #1).
#
# CI_REGISTRY_IMAGE is derived from the instance external_url; the registry can
# live on a different host, and pushing to the wrong one returns 404 on the
# manifest PUT — after a full build and a green smoke. Pin the composed path.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }

grep -q -- '--image "\$CI_REGISTRY/\$CI_PROJECT_PATH"' "$CI" \
  && ok "image path composed from CI_REGISTRY" \
  || fail "--image must be \$CI_REGISTRY/\$CI_PROJECT_PATH"

# Comments may mention the variable by name; only live lines matter.
if grep -vE '^\s*#' "$CI" | grep -q 'CI_REGISTRY_IMAGE'; then
  fail "CI_REGISTRY_IMAGE used — it follows external_url, not registry_external_url"
else
  ok "CI_REGISTRY_IMAGE not used for the push target"
fi

finish
