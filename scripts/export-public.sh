#!/usr/bin/env bash
# Export the public tree as one orphan commit.
#
# The public repository never receives this history: it receives a single
# commit whose tree is `git archive` of the current branch, minus everything
# internal, with `public/LICENSE` placed as the repository licence.
#
# Usage:
#   scripts/export-public.sh --tag <tag> [--ref <branch>] [--dry-run]
#
#   --tag      required; becomes the commit subject ("Release: <tag>")
#   --ref      branch/ref to export (default: current HEAD)
#   --dry-run  build and verify everything, print the report, do not create
#              the orphan branch
#
# Exit 0 = export prepared (or dry run clean), 1 = refused, 2 = usage error.
#
# The script never pushes. A push is a separate, reviewed step; set the guard
#   git config remote.github.push refs/heads/public:refs/heads/main
# so a hand-typed `git push github main` cannot publish the private history.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_DIR=$(pwd)

TAG=""; REF="HEAD"; DRY=0
usage() { awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) TAG="$2"; shift 2 ;;
    --ref) REF="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "export-public: unknown flag $1" >&2; exit 2 ;;
  esac
done

die() { echo "✗ $*" >&2; exit 1; }
[[ -n "$TAG" ]] || { echo "✗ --tag is required (see --help)" >&2; exit 2; }

git rev-parse --git-dir >/dev/null 2>&1 || die "not a git checkout"
[[ -f public/LICENSE ]] || die "public/LICENSE overlay is missing"
[[ -f docs/RELEASING.md ]] || die "docs/RELEASING.md is missing (the public operator doc)"

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
OUT="$WORK/tree"; mkdir -p "$OUT"

# 1. Materialise the tree, minus the internal-only paths.
git archive --format=tar "$REF" | tar -x -C "$OUT"
rm -f "$OUT/PUBLISHING.md"
rm -rf "$OUT/public"
[[ -f "$OUT/README.md" ]] || die "the export has no README.md"

# 2. Second net: neutralise tracker references and refuse internal patterns.
#    The source tree is expected to be clean already; this catches a slip.
#    The source tree is expected to be clean already; this catches a slip.
#    grep exits 1 when it finds nothing, which is the good case here.
(cd "$OUT" && grep -rlE 'oc/ossmb#[0-9]+' . 2>/dev/null || true) | while read -r f; do
  sed -i 's|(spec: oc/ossmb#[0-9]\+)|(spec #1)|g; s|(oc/ossmb#[0-9]\+)|(spec #1)|g; s|spec: oc/ossmb#[0-9]\+|spec #1|g' "$OUT/${f#./}"
done

REFUSED='farhome|ossmb|/shared/|grr-poc|gt\.farhome|reg\.farhome'
# The scanners themselves name the patterns; excluding them is deliberate and
# narrow (they ship, so they are reviewed as part of the export).
HITS=$(cd "$OUT" && grep -rnE "$REFUSED" . 2>/dev/null \
        | grep -vE '^\./scripts/export-public\.sh:' \
        | grep -vE '^\./tests/T-20-public-export\.sh:' \
        | head -n 20 || true)
if [[ -n "$HITS" ]]; then
  echo "✗ the export still carries internal references:" >&2
  printf '%s\n' "$HITS" | sed 's/^/    /' >&2
  exit 1
fi

# 3. The licence comes from the overlay, never from the private tree.
cp public/LICENSE "$OUT/LICENSE" 2>/dev/null || cp "$REPO_DIR/public/LICENSE" "$OUT/LICENSE"

# 4. Report before touching any branch.
COUNT=$(cd "$OUT" && find . -type f | wc -l)
echo "▸ export of $REF ($COUNT files)"
(cd "$OUT" && find . -type f -print | sed 's|^\./||' | sort) | sed 's/^/    /'

if [[ "$DRY" -eq 1 ]]; then
  echo "▸ dry run: no branch created"
  echo "  licence: $(head -n1 "$OUT/LICENSE")"
  exit 0
fi

# 5. One orphan commit with a public identity. Plumbing is used on purpose:
#    the commit is built from the exported directory into this repository's
#    object store, so the branch is pushable, while the working tree and the
#    reflog of the private branch are left untouched.
AUTHOR_NAME=${GEARRIUM_PUBLIC_AUTHOR_NAME:-Gearrium}
AUTHOR_EMAIL=${GEARRIUM_PUBLIC_AUTHOR_EMAIL:-noreply@gearrium.com}

GIT_INDEX_FILE="$WORK/index" git --work-tree="$OUT" add -A
TREE=$(GIT_INDEX_FILE="$WORK/index" git write-tree)
COMMIT=$(GIT_AUTHOR_NAME="$AUTHOR_NAME" GIT_AUTHOR_EMAIL="$AUTHOR_EMAIL" \
         GIT_COMMITTER_NAME="$AUTHOR_NAME" GIT_COMMITTER_EMAIL="$AUTHOR_EMAIL" \
         git commit-tree "$TREE" -m "Release: $TAG")
git update-ref refs/heads/public "$COMMIT"

FILES_IN_COMMIT=$(git ls-tree -r --name-only "$COMMIT" | wc -l)
echo "▸ orphan commit on branch 'public': $COMMIT ($FILES_IN_COMMIT files)"
echo "  author: $AUTHOR_NAME <$AUTHOR_EMAIL>"
echo "  history: $(git rev-list --count "$COMMIT") commit(s)"
echo "  next:   git push --force-with-lease github public:main"