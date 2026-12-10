#!/usr/bin/env bash
# T-09 — the GHCR build workflow is structurally sound (spec #1).
#
# The workflow is the only place a published image can come from, so its
# contract is checked: both triggers, least-privilege permissions, a mandatory
# checksum step before the build, the sanitiser, tags that cannot overwrite the
# standard line, no hard-coded credentials, and timeouts.
. "$(dirname "$0")/_lib.sh"

WF="$REPO_DIR/.github/workflows/build-distroless.yml"
if [ ! -f "$WF" ]; then
  fail "workflow missing: .github/workflows/build-distroless.yml"
  finish
fi
ok "workflow present"

# 1. Parses as YAML. PyYAML is optional on the build hosts; fall back to a
#    structural grep when the module is absent (the schema check needs the map).
YAML_OK=0
if python3 -c 'import yaml' >/dev/null 2>&1; then
  if python3 -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" "$WF" 2>/dev/null; then
    YAML_OK=1; ok "YAML parses (PyYAML)"
  else
    fail "YAML does not parse"
  fi
else
  skip "PyYAML not installed — YAML parse delegated to actionlint"
  YAML_OK=1
fi

# 2. Both triggers. `on:` may be quoted in YAML 1.1 parsers, accept both spellings.
if grep -qE '^"?on"?:' "$WF" && grep -q 'workflow_dispatch:' "$WF" \
   && grep -qE '^\s{2}release:' "$WF"; then
  ok "triggers: workflow_dispatch + release(published)"
else
  fail "expected on: workflow_dispatch and on: release"
fi
grep -q 'types: \[published\]' "$WF" && ok "release trigger is types:[published]" \
  || fail "release trigger must be types:[published]"

for inp in artifact_url artifact_sha256 version edition; do
  grep -qE "^\s{6}$inp:" "$WF" && ok "dispatch input: $inp" || fail "missing dispatch input: $inp"
done

# 3. Least privilege: contents read, packages write — and nothing else.
PERMS=$(sed -n '/^permissions:/,/^[a-z]/p' "$WF")
printf '%s\n' "$PERMS" | grep -qE '^\s{2}contents: read' \
  && ok "permissions: contents read" || fail "permissions must grant contents: read"
printf '%s\n' "$PERMS" | grep -qE '^\s{2}packages: write' \
  && ok "permissions: packages write" || fail "permissions must grant packages: write"
if printf '%s\n' "$PERMS" | grep -qE '^\s{2}[a-z-]+: write' \
   && [ "$(printf '%s\n' "$PERMS" | grep -cE '^\s{2}[a-z-]+: write')" -gt 1 ]; then
  fail "extra write scope granted (only packages may be write)"
else
  ok "no extra write scopes"
fi

# 4. Checksum is verified before anything is built, and it is required.
grep -q 'artifact_sha256:' "$WF" && grep -q 'sha256sum -c' "$WF" \
  && ok "sha256 verified with sha256sum -c" || fail "workflow must verify the artefact checksum"
if awk '/verify sha256/,/Sanitise/' "$WF" | grep -q 'sha256sum -c'; then
  ok "checksum step precedes the build"
else
  fail "checksum verification must run before the build step"
fi
grep -qE 'sha256 is required|sha256 is not a sha256 hex digest' "$WF" \
  && ok "a missing/short checksum aborts the run" || fail "no guard for a missing checksum"

# 5. The sanitiser runs in CI (owner rule: artefacts are cleaned before build).
grep -q 'scripts/sanitize-artifact.sh' "$WF" \
  && ok "CI calls the artefact sanitiser" || fail "CI must call scripts/sanitize-artifact.sh"

# 6. Tag policy: community must not take bare `latest`, and the public workflow
#    must not be able to build the standard line at all (it lives in a public
#    repository with packages: write — an org-level token could publish the
#    paid edition otherwise).
if grep -q 'latest-community' "$WF"; then
  ok "community line tags latest-community"
else
  fail "community tag policy missing"
fi
grep -qE 'tags="\$\{short\} \$\{version\}' "$WF" \
  && ok "sha + version tags emitted" || fail "expected <sha> and <version> tags"
if grep -qE 'tags="\$\{short\} \$\{version\} latest"' "$WF"; then
  fail "the public workflow still emits a bare latest tag"
else
  ok "no bare latest tag is ever emitted here"
fi
if [ "$(grep -cE '^          - standard$' "$WF")" -ne 0 ]; then
  fail "the dispatch input still offers the standard edition"
else
  ok "dispatch input offers community only"
fi
grep -q 'standard line is published from the internal pipeline' "$WF" \
  && ok "an explicit guard rejects standard input" \
  || fail "workflow must fail loudly on a standard edition/bundle"
grep -q 'edition="standard"' "$WF" && fail "workflow still assigns edition=standard" \
  || ok "nothing in the workflow assigns the standard edition"

# 7. Push target is the org registry via the job token, never a PAT.
grep -q 'REGISTRY: ghcr.io' "$WF" && ok "registry pinned to ghcr.io" || fail "registry not set to ghcr.io"
grep -q 'secrets.GITHUB_TOKEN' "$WF" && ok "authenticates with secrets.GITHUB_TOKEN" \
  || fail "must use secrets.GITHUB_TOKEN"
# A literal credential means a value that is not an expression (${{ … }}).
if grep -qE '(ghp_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9]{20,}|(password|token|username): *[^$[:space:]][^[:space:]]*)' "$WF"; then
  fail "workflow appears to hard-code a credential"
else
  ok "no hard-coded credentials"
fi

# 8. Concurrency and timeouts: two paths must not race the moving tag.
grep -q '^concurrency:' "$WF" && grep -q 'cancel-in-progress: false' "$WF" \
  && ok "concurrency keyed per edition, no cancel" || fail "concurrency/cancel-in-progress policy missing"
grep -q 'timeout-minutes:' "$WF" && ok "job timeout set" || fail "job timeout missing"

# 9a. Push trigger + repository-variable defaults: "push the repo" is the
#     normal path — the workflow must read the artefact from repo variables and
#     not fail on a bare push when they are unset.
grep -qE '^  push:' "$WF" && ok "push trigger present" || fail "workflow must trigger on push to the packaging repo"
grep -q 'vars.GEARRIUM_ARTIFACT_URL' "$WF" && ok "artefact can come from repository variables" \
  || fail "push path needs vars.GEARRIUM_ARTIFACT_URL"
grep -qE '^\s+if: \$\{\{ github.event_name != .push.' "$WF" \
  && ok "bare push without an artefact is skipped, not failed" \
  || fail "job needs an if: guard so a push without variables does not fail"

# 9b. The release path must actually publish: the script never pushes blindly,
#     so the workflow has to pass --push. Without it the image stays on the
#     runner and the registry never sees a build.
if awk '/ci-build-local.sh/,/^\s*$/' "$WF" | grep -q -- '--push'; then
  ok "build step pushes to the registry (--push)"
else
  fail "build step must pass --push, otherwise nothing is published"
fi

# 9. The actual build goes through the shared script (single source of truth).
grep -q 'scripts/ci-build-local.sh' "$WF" \
  && ok "build delegated to scripts/ci-build-local.sh" \
  || fail "workflow must call the shared build script, not inline docker build"

finish