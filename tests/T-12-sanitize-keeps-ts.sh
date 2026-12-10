#!/usr/bin/env bash
# T-12 — the sanitiser must not break a tree that ships a .ts config (spec #1).
#
# `next start` loads next.config.ts through a TypeScript loader; if the sanitiser
# strips `typescript`, Next tries `npm install --save-dev typescript` at boot and
# the distroless container dies (no npm, no network). This regression cost a
# full CI cycle, so it is pinned here.
. "$(dirname "$0")/_lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mk_tree() { # mk_tree <dir> <with-next-config-ts:0|1>
  local d="$1" ts="$2"
  mkdir -p "$d/node_modules/typescript" "$d/node_modules/eslint/bin" "$d/.next"
  echo "module.exports={}" > "$d/node_modules/typescript/index.js"
  echo "x" > "$d/node_modules/eslint/bin/eslint.js"
  echo '{"name":"x"}' > "$d/package.json"
  echo "BUILD_ID" > "$d/.next/BUILD_ID"
  [ "$ts" = "1" ] && echo "export default {}" > "$d/next.config.ts"
}

# 1. A tree with next.config.ts keeps typescript, drops other dev deps.
mk_tree "$TMP/withts" 1
bash "$REPO_DIR/scripts/sanitize-artifact.sh" "$TMP/withts" >/dev/null 2>&1 \
  || fail "sanitiser rejected a clean tree"
[ -d "$TMP/withts/node_modules/typescript" ] \
  && ok "typescript kept when next.config.ts is present" \
  || fail "typescript was removed but the tree loads a .ts config"
[ -d "$TMP/withts/node_modules/eslint" ] \
  && fail "eslint should still be dropped" || ok "other dev deps still dropped"

# 2. A tree without a .ts config still has typescript stripped (nothing loads it).
mk_tree "$TMP/nots" 0
bash "$REPO_DIR/scripts/sanitize-artifact.sh" "$TMP/nots" >/dev/null 2>&1 \
  || fail "sanitiser rejected a clean tree"
[ -d "$TMP/nots/node_modules/typescript" ] \
  && fail "typescript should be dropped when nothing .ts is loaded" \
  || ok "typescript dropped without a .ts config"

finish
