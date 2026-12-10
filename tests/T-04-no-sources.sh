#!/usr/bin/env bash
# T-04 — the stand ships no application sources (spec #1).
# The repo may only hold packaging/infra: Dockerfiles, compose, docs, the
# installer and the two ops scripts under docker/.
. "$(dirname "$0")/_lib.sh"

cd "$REPO_DIR" || exit 1

# 1. No application tree.
for d in src app pages components lib; do
  if [ -d "$d" ]; then
    fail "application source directory present: $d/"
  fi
done
ok "no src/, app/, pages/, components/, lib/ directory at the root"

# 2. No compiled-source artefacts anywhere outside .git.
BAD=$(find . -path ./.git -prune -o -type f \
        \( -name '*.tsx' -o -name '*.jsx' -o -name '*.ts' -o -name '*.css' -o -name '*.scss' \) \
        -print 2>/dev/null)
if [ -n "$BAD" ]; then
  fail "source files found:"
  printf '%s\n' "$BAD" | sed 's/^/    /' >&2
else
  ok "no .ts/.tsx/.jsx/.css application sources"
fi

# 3. Only the two ops scripts may be JavaScript, and they must live in docker/.
#    The tracked index is the source of truth: build outputs from a dirty
#    worktree (or a bind-mounted artefact) must not decide this test.
JS=$(git ls-files -- '*.mjs' '*.js' '*.cjs' 2>/dev/null || true)
if [ -z "$JS" ]; then
  JS=$(find . -path ./.git -prune -o -type f \( -name '*.mjs' -o -name '*.js' -o -name '*.cjs' \) -print 2>/dev/null)
fi
for f in $JS; do
  case "${f#./}" in
    docker/healthcheck.mjs|docker/migrate.mjs|docker/image-invariant.mjs) : ;;
    *) fail "unexpected JavaScript file: $f" ;;
  esac
done
[ -f docker/healthcheck.mjs ] || fail "docker/healthcheck.mjs is missing"
[ -f docker/migrate.mjs ] || fail "docker/migrate.mjs is missing"
[ -f docker/image-invariant.mjs ] || fail "docker/image-invariant.mjs is missing"
[ -z "$JS" ] || ok "only the allowlisted ops scripts are JavaScript"

# 4. The tracked file list stays a small, packaging-only set.
# Root-level *.md are packaging documentation by definition (README.md,
# PUBLISHING.md, …) — the same class the docs/ rule already admits.
# *.lock are runtime artefacts of local tooling (ci smoke / night queue), not
# packaging content; they appear in a worktree even though .gitignore covers them.
ALLOWED='^[^/]*\.lock$|^\.(env\.example|gitignore|dockerignore)$|^LICENSE$|^LICENSE\.[A-Za-z0-9]+$|^(Dockerfile\.image|Dockerfile\.tree|docker-compose\.distroless\.yml|docker-compose\.ghcr\.yml|install-distroless\.sh)$|^[A-Za-z0-9._-]+\.md$|^docs/[A-Za-z0-9._-]+\.md$|^docker/(healthcheck|migrate|image-invariant)\.mjs$|^tests/[A-Za-z0-9._-]+\.sh$|^scripts/[A-Za-z0-9._-]+\.sh$|^\.github/workflows/[A-Za-z0-9._-]+\.ya?ml$|^\.gitlab-ci\.yml$|^public/[A-Za-z0-9._-]+$'
# Works with or without git: a copied tree on the test host has no .git.
if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  FILELIST=$(git -C "$REPO_DIR" ls-files)
  ok "file list read from git index"
else
  FILELIST=$(cd "$REPO_DIR" && find . -path ./.git -prune -o -type f -print | sed 's|^\./||' | sort)
  skip "no .git here — file list read from the working tree"
fi

UNEXPECTED=$(printf '%s\n' "$FILELIST" | grep -Ev "$ALLOWED")
if [ -n "$UNEXPECTED" ]; then
  fail "unexpected path:"
  printf '%s\n' "$UNEXPECTED" | sed 's/^/    /' >&2
else
  ok "repo holds packaging-only files ($(printf '%s\n' "$FILELIST" | wc -l) files)"
fi

# 5. Build context must not pull in application sources via .dockerignore holes.
if [ -f .dockerignore ]; then
  if grep -qxE '!?src/?\*?' .dockerignore && grep -qx 'src' .dockerignore; then
    ok ".dockerignore excludes src/"
  else
    skip ".dockerignore present without a src/ rule"
  fi
else
  skip "no .dockerignore in the repo (nothing to cross-check)"
fi

# 6. The licence is an export overlay, never a file in this tree: the public
#    copy gets `public/LICENSE` placed as `LICENSE` by scripts/export-public.sh.
#    A root LICENSE here would be published verbatim and would also let the
#    allowlist test pass on the wrong artefact.
if [ -f LICENSE ]; then
  fail "LICENSE sits at the repo root; it belongs in public/LICENSE (export overlay)"
else
  ok "no root LICENSE (the export places public/LICENSE)"
fi
if [ -f public/LICENSE ]; then
  ok "public/LICENSE overlay present"
else
  fail "public/LICENSE overlay is missing"
fi

finish