#!/usr/bin/env bash
# T-16 — .gitlab-ci.yml must parse as YAML (spec #1).
#
# A comment at zero indentation inside a `|` block scalar silently ended the
# script and broke the whole pipeline ("did not find expected '-' indicator").
# The static stage cannot report this — the pipeline never starts — so the
# parse is pinned in the suite that runs everywhere.
. "$(dirname "$0")/_lib.sh"

CI="$REPO_DIR/.gitlab-ci.yml"
[ -f "$CI" ] || { fail "no .gitlab-ci.yml"; finish; }

if python3 -c 'import yaml' >/dev/null 2>&1; then
  python3 -c "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert isinstance(d, dict), 'top level must be a mapping'
stages = d.get('stages')
assert isinstance(stages, list) and stages, 'stages must be a non-empty list'
for job in ('static-tests', 'build-distroless'):
    assert job in d, 'missing job: ' + job
    assert isinstance(d[job], dict) and 'script' in d[job], job + ' needs a script'
" "$CI" && ok "pipeline YAML parses and declares both stages" \
     || fail "pipeline YAML is invalid or incomplete"
else
  skip "PyYAML not installed — parse checked by the GitLab linter"
fi

finish
