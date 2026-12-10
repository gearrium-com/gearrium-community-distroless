#!/usr/bin/env bash
# T-13 — the GitLab pipeline must not label a tree build as community (spec #1).
#
# The smoke check asserts builder-token = 404 for community and 401 otherwise.
# A compiled-tree fallback is a STANDARD build, so declaring edition=community
# for it fails on a perfectly good image. This pins the mapping.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }

# 1. The edition is decided per input branch, not globally.
grep -q 'input: compiled release tree' "$CI" \
  && ok "tree branch is labelled as a standard build" \
  || fail "tree branch must state it is a standard build (mechanics only)"
grep -qE 'edition="\$\{RELEASE_EDITION:-standard\}"' "$CI" \
  && ok "tree input defaults to edition=standard" || fail "tree input must default to standard"
grep -qE 'edition="\$\{RELEASE_EDITION:-community\}"' "$CI" \
  && ok "vendor bundle defaults to edition=community" || fail "bundle input must default to community"

# 2. The script receives the decided value, not a hardcoded community.
grep -qE '^\s+--edition "\$edition"' "$CI" \
  && ok "build script receives the computed edition" \
  || fail "--edition must use \$edition, not a hardcoded value"

finish
