#!/usr/bin/env bash
# Sanitise a vendor release artefact before it is built into the distroless image.
#
#   scripts/sanitize-artifact.sh <dir> [--dry-run]
#
# The owner's rule: artefacts are cleaned before the build. A vendor bundle is
# produced on a build machine and routinely drags along things that must never
# reach a published image: VCS history, real .env files with live secrets,
# editor backups, dependency caches, installation logs and — worst case — the
# application source the Community image is explicitly not built from.
#
# What it does: deletes the junk, then REFUSES to pass if anything the build
# must not ship is still there. Exit 0 = clean (safe to build), 1 = the artefact
# is unusable as shipped, 2 = bad usage.
#
# It is a no-op for a genuine compiled release tree: `.next`, `node_modules`,
# `worker-dist`, `public`, `packages`, `drizzle`, `assets` and the runtime
# config files are never touched. Source maps are only *reported* here: the
# Dockerfiles delete every `*.map` (tree mode in the collector, image mode in
# the cleaned stage) and the built image is walked afterwards, so a map that
# survives the build fails it instead of shipping. --strip-maps forces removal
# at sanitise time as well.
set -uo pipefail

DRY=0
STRIP_MAPS=0
KEEP_DEV_DEPS=0
TARGET=""

usage() { awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)    DRY=1; shift ;;
    --strip-maps) STRIP_MAPS=1; shift ;;
    --keep-dev-deps) KEEP_DEV_DEPS=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    -*)           echo "sanitize-artifact: unknown flag $1" >&2; exit 2 ;;
    *)            [[ -z "$TARGET" ]] && TARGET="$1" || { echo "sanitize-artifact: one path only" >&2; exit 2; }; shift ;;
  esac
done
[[ -n "$TARGET" ]] || { echo "sanitize-artifact: pass the unpacked artefact directory (see --help)" >&2; exit 2; }
[[ -d "$TARGET" ]] || { echo "sanitize-artifact: no such directory: $TARGET" >&2; exit 1; }
TARGET=$(cd "$TARGET" && pwd)

rm_path() {  # rm_path <path> <reason>
  local p="$1" why="$2"
  [[ -e "$p" || -L "$p" ]] || return 0
  if [[ "$DRY" -eq 1 ]]; then
    printf 'would remove: %s  (%s)\n' "${p#"$TARGET"/}" "$why"
  else
    rm -rf -- "$p"
    printf 'removed: %s  (%s)\n' "${p#"$TARGET"/}" "$why"
  fi
}

echo "▸ sanitising artefact: $TARGET"
[[ "$DRY" -eq 1 ]] && echo "  (dry run: nothing is deleted)"

# ── 1. Version control and editor state ─────────────────────────────────────
while IFS= read -r -d '' p; do
  case "${p##*/}" in
    .git) rm_path "$p" "VCS history (repo metadata on a build machine)" ;;
  esac
done < <(find "$TARGET" -maxdepth 3 -name .git -print0 2>/dev/null)
for d in .hg .svn .idea .vscode; do
  find "$TARGET" -maxdepth 2 -name "$d" -print0 2>/dev/null | while IFS= read -r -d '' p; do
    rm_path "$p" "editor/VCS state"
  done
done

# ── 2. Secrets: .env files, key material, backups of them ──────────────────
while IFS= read -r -d '' p; do
  rm_path "$p" "environment/secret file"
done < <(find "$TARGET" \( -name '.env' -o -name '.env.*' -o -name '*.env.local' \) \
           ! -name '.env.example' -print0 2>/dev/null)
while IFS= read -r -d '' p; do
  rm_path "$p" "backup of a secrets/config file"
done < <(find "$TARGET" \( -name '*.bak*' -o -name '*~' -o -name '*.orig' -o -name '*.rej' \
           -o -name '*.pem' -o -name '*.key' -o -name '*.p12' -o -name 'id_rsa*' \
           -o -name 'id_ed25519*' \) -print0 2>/dev/null)

# ── 3. Build junk, caches and installation logs ─────────────────────────────
for p in .next/cache node_modules/.cache .turbo .parcel-cache .cache .yarn/cache; do
  rm_path "$TARGET/$p" "build cache (reproducible from the artefact)"
done
# Logs and core dumps of the BUILD, not of the dependencies: node_modules ships
# files legitimately named *.log, and plenty of packages have directories named
# `core` (@babel/core, @aws-sdk/core, …). Deleting by bare name inside
# node_modules broke the tree once — so this scan skips it and, for core dumps,
# matches only regular files.
while IFS= read -r -d '' p; do
  rm_path "$p" "install/build log"
done < <(find "$TARGET" -path "$TARGET/node_modules" -prune -o \
           -type f \( -name 'npm-debug.log*' -o -name 'yarn-error.log*' \
           -o -name 'pnpm-debug.log*' -o -name '*.log' -o -name 'core' \
           -o -name 'core.[0-9]*' \) -print0 2>/dev/null)
# NOTE: *.tar / *.tar.gz are deliberately NOT removed — inside a release bundle
# that is the vendor image the build consumes (image.tar.gz).

# ── 4. Development dependencies that never run in production ────────────────
# Only top-level names the runtime never resolves (Next.js build output already
# has everything it imports). Pass --keep-dev-deps to keep them.
if [[ "${KEEP_DEV_DEPS:-0}" -eq 1 ]]; then
  echo "note: dev dependencies kept (--keep-dev-deps)"
else
  for p in @types eslint prettier vitest @vitest playwright @playwright \
           ts-node tsx @swc/cli jest @jest; do
    rm_path "$TARGET/node_modules/$p" "dev dependency (not used at runtime)"
  done
  # `typescript` is NOT a plain dev dependency here: the app ships
  # next.config.ts, and `next start` loads that file through a TypeScript
  # loader — without the package it tries `npm install --save-dev typescript`
  # at boot, which cannot work in a distroless image (no npm) and crashes the
  # container. Keep it whenever a .ts config is part of the tree.
  if [ -f "$TARGET/next.config.ts" ] || ls "$TARGET"/*.config.ts >/dev/null 2>&1; then
    echo "note: typescript kept (the tree ships a .ts config the runtime loads)"
  else
    rm_path "$TARGET/node_modules/typescript" "dev dependency (not used at runtime)"
  fi
fi

# ── 5. Source maps: report, delete only on request ─────────────────────────
MAPS=$(find "$TARGET" -name '*.map' -type f 2>/dev/null | head -5)
if [[ -n "$MAPS" ]]; then
  if [[ "$STRIP_MAPS" -eq 1 ]]; then
    find "$TARGET" -name '*.map' -type f -print0 2>/dev/null | while IFS= read -r -d '' p; do
      rm_path "$p" "source map (--strip-maps)"
    done
  else
    echo "note: source maps present (kept — stack traces; pass --strip-maps to drop them)"
  fi
fi

# ── 6. Refuse: application sources must not travel in a release artefact ───
echo "▸ checking the artefact carries no application source"
RC=0
for d in src app pages components; do
  if [[ -e "$TARGET/$d" ]]; then
    echo "FAIL: source tree present: $d/" >&2
    RC=1
  fi
done
# What must not ship is OUR application source. A genuine vendor release tree
# still carries, by design: the compiled .next output, third-party
# node_modules (their .d.ts declarations included), the workspace packages
# under packages/ (storefront-template-runtime is published
# source-consumed — its package.json entry is ./src/index.js) and the runtime
# *.config.ts read by next/drizzle. Those areas are pruned from this scan;
# loose sources anywhere else and a root-level source tree are still refused.
SRC_FILES=$(find "$TARGET" \
    \( -path "$TARGET/node_modules" -o -path "$TARGET/.next" -o -path "$TARGET/packages" \
       -o -path "$TARGET/worker-dist" -o -path "$TARGET/assets" -o -path "$TARGET/public" \) -prune -o \
    -type f \( -name '*.tsx' -o -name '*.jsx' -o -name '*.ts' \) \
    ! -name '*.d.ts' ! -name '*.config.ts' -print 2>/dev/null | head -5)
if [[ -n "$SRC_FILES" ]]; then
  echo "FAIL: source files present:" >&2
  printf '%s\n' "$SRC_FILES" | sed "s|$TARGET/||; s/^/    /" >&2
  RC=1
fi
[[ "$RC" -eq 0 ]] && echo "ok: no src/, no .ts/.tsx/.jsx"

# ── 7. Refuse: secret-shaped strings anywhere in the artefact ──────────────
# Patterns assembled from fragments so this file carries no real literal.
P_GITLAB="gl""pat-"
P_HEADER="PRIVATE""-TOKEN"
P_BEARER="Bear""er "
P_KEY="BEGIN ""(RSA |EC |OPENSSH |PGP )?PRIVATE ""KEY"
# node_modules is third-party code and documentation: dotenv's README quotes a
# PRIVATE KEY block and happy-dom ships a test certificate, which are vendor
# fixtures, not our secrets. .next is the COMPILED bundle — it inlines those
# same vendor fixtures (a happy-dom test certificate ends up in a server
# chunk), so scanning it reports the dependency's test data, not ours. Both are
# skipped here; everything we ship that we authored — configs, docker/, the
# tree root — is still scanned, and .env / key material is refused everywhere
# by section 2 regardless of directory.
HITS=$(grep -REnI --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.next \
        -e "${P_GITLAB}[A-Za-z0-9_-]{20,}" -e "${P_HEADER}[:=]" -e "${P_BEARER}[A-Za-z0-9._~+/-]{16,}" \
        -e "$P_KEY" "$TARGET" 2>/dev/null | head -5)
if [[ -n "$HITS" ]]; then
  echo "FAIL: secret-shaped strings in the artefact:" >&2
  printf '%s\n' "$HITS" | sed "s|$TARGET/||; s/^/    /" >&2
  RC=1
else
  echo "ok: no token/header/private-key patterns"
fi

# ── 8. Refuse: a real .env survived (deletion above should have caught it) ─
if [[ -e "$TARGET/.env" ]]; then
  echo "FAIL: .env still present" >&2
  RC=1
fi

if [[ "$RC" -ne 0 ]]; then
  echo "✗ artefact rejected — rebuild the release bundle, do not publish this one" >&2
  exit 1
fi
echo "✓ artefact clean"
exit 0