#!/usr/bin/env bash
# T-20 — the public export is a single scrubbed commit (spec #1).
#
# The public repository must never receive this history: internal tracker
# references, internal hosts and paths live in it. The export therefore
# re-roots a cleaned tree on one orphan commit, and the licence arrives as an
# overlay rather than as a file inside the private tree.
#
# Static checks only: the export runs with --dry-run (no branch is created), so
# the suite stays read-only with respect to git refs.
. "$(dirname "$0")/_lib.sh"

EX="$REPO_DIR/scripts/export-public.sh"
[ -f "$EX" ] || { fail "scripts/export-public.sh is missing"; finish; }
bash -n "$EX" && ok "export script passes bash -n" || { fail "export script has a syntax error"; finish; }

# 1. Contract checks on the script itself.
grep -q 'git archive' "$EX" && ok "export starts from git archive" || fail "export must archive a ref, not copy the worktree"
grep -q 'PUBLISHING.md' "$EX" && ok "export drops PUBLISHING.md" || fail "PUBLISHING.md must not be exported"
grep -q 'commit-tree' "$EX" && ok "export builds one commit-tree (orphan)" || fail "no orphan commit in the export"
grep -q 'refs/heads/public' "$EX" && ok "export writes branch 'public'" || fail "no public branch ref"
grep -qE 'if \[\[ "\$DRY" -eq 1 \]\]' "$EX" && ok "export supports --dry-run" || fail "no --dry-run path"
if grep -qE '^[[:space:]]*git push' "$EX"; then
  fail "the export must not push by itself (a reviewed push is a separate step)"
else
  ok "export never pushes"
fi

# 2. The refusal net covers the internal patterns the verdict named.
for pat in farhome ossmb '/shared/' grr-poc; do
  grep -qF "$pat" "$EX" && ok "refusal net covers '$pat'" || fail "refusal net misses '$pat'"
done

# 3. Licence: overlay only. A root LICENSE would ship verbatim and confuse the
#    packaging-only rule (T-04 asserts the same pairing from the other side).
if [ -f "$REPO_DIR/LICENSE" ]; then
  fail "LICENSE must not sit at the repo root (public/LICENSE is the overlay)"
else
  ok "no root LICENSE"
fi
if [ -f "$REPO_DIR/public/LICENSE" ]; then
  grep -qi 'terms of use' "$REPO_DIR/public/LICENSE" \
    && ok "public/LICENSE points at the Terms of Use" \
    || fail "public/LICENSE does not mention the Terms of Use"
  grep -qi 'vendor' "$REPO_DIR/public/LICENSE" \
    && ok "public/LICENSE separates the application licence" \
    || fail "public/LICENSE must state the application is under vendor terms"
else
  fail "public/LICENSE overlay is missing"
fi

# 4. A live dry run against this checkout: it must succeed and print the plan.
#    A tree copied onto a test host can carry a .git owned by another user;
#    safe.directory is scoped to this one path via the environment, so the run
#    exercises the real script without touching any config.
if ! git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1 \
   && ! GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$REPO_DIR" \
        git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  skip "no readable git checkout here — live dry run skipped"
elif DRYOUT=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$REPO_DIR" \
              bash "$EX" --tag 0.0.0-test --dry-run 2>&1); then
  ok "dry run of the export succeeds on this tree"
  printf '%s\n' "$DRYOUT" | grep -q 'dry run: no branch created' \
    && ok "dry run reports that no branch was created" \
    || fail "dry run output is missing its confirmation line"
  printf '%s\n' "$DRYOUT" | grep -qE '^    .*README\.md' \
    && ok "dry run lists the exported files" || fail "dry run does not list the tree"
  printf '%s\n' "$DRYOUT" | grep -q 'PUBLISHING.md' \
    && fail "the export still lists PUBLISHING.md" || ok "PUBLISHING.md is not exported"
else
  fail "dry run failed:"
  printf '%s\n' "$DRYOUT" | sed 's/^/    /' >&2
fi

# 5. The public operator doc exists and carries no internal paths.
REL="$REPO_DIR/docs/RELEASING.md"
if [ -f "$REL" ]; then
  ok "docs/RELEASING.md present"
  if grep -qE 'farhome|ossmb|/shared/|grr-poc' "$REL"; then
    fail "docs/RELEASING.md carries an internal reference"
  else
    ok "docs/RELEASING.md is free of internal references"
  fi
else
  fail "docs/RELEASING.md is missing (the public replacement for PUBLISHING.md)"
fi

finish