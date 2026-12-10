#!/usr/bin/env bash
# T-11 — the artefact sanitiser actually cleans and actually refuses
# (spec #1, owner rule "clean the artefacts before the build").
#
# Fixtures are built in a temp dir: a dirty release tree that the sanitiser must
# tidy, a tree carrying application sources that must be rejected, and a file
# set that must be left untouched (docker/*.mjs, .next, node_modules core).
. "$(dirname "$0")/_lib.sh"

SAN="$REPO_DIR/scripts/sanitize-artifact.sh"
[ -f "$SAN" ] || { fail "scripts/sanitize-artifact.sh is missing"; finish; }

bash -n "$SAN" && ok "sanitiser passes bash -n" || { fail "sanitiser has a syntax error"; finish; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# ── fixture: a dirty but legitimate compiled release tree ──────────────────
make_dirty() {
  local d="$1"
  mkdir -p "$d/.next/static" "$d/.next/cache/webpack" "$d/node_modules/next/dist/bin" \
           "$d/node_modules/@types/node" "$d/node_modules/typescript/lib" "$d/node_modules/sharp" \
           "$d/node_modules/.cache" \
           "$d/docker" "$d/public/uploads" "$d/worker-dist"
  echo '{"version":3}'                     > "$d/.next/BUILD_ID"
  echo 'console.log(1)'                    > "$d/.next/static/chunk.js"
  echo 'cache'                             > "$d/.next/cache/webpack/x.pack"
  echo '{"name":"next"}'                   > "$d/node_modules/next/package.json"
  echo 'lib'                               > "$d/node_modules/sharp/lib.node"
  echo 'types'                             > "$d/node_modules/@types/node/index.d.ts"
  echo 'tsc'                               > "$d/node_modules/typescript/lib/tsc.js"
  echo 'migrate'                           > "$d/docker/migrate.mjs"
  echo 'health'                            > "$d/docker/healthcheck.mjs"
  echo 'worker'                            > "$d/worker-dist/queue.js"
  # … plus everything that must go:
  mkdir -p "$d/.git/objects" "$d/.idea"
  echo 'ref: refs/heads/main'              > "$d/.git/HEAD"
  echo 'history'                           > "$d/.git/objects/pack"
  echo 'project'                           > "$d/.idea/workspace.xml"
  echo 'AUTH_SECRET=supersecret'           > "$d/.env"
  echo 'POSTGRES_PASSWORD=other'           > "$d/.env.local"
  echo 'PLACEHOLDER='                      > "$d/.env.example"
  echo 'old'                               > "$d/package.json.bak"
  echo 'junk'                              > "$d/npm-debug.log"
  echo 'junk'                              > "$d/node_modules/.cache/x"
  echo 'x'                                 > "$d/.next/cache/webpack/y.pack"
  mkdir -p "$d/.turbo"; echo 'x'           > "$d/.turbo/turbo-build.log"
}
F1="$TMP/dirty"; make_dirty "$F1"

if bash "$SAN" "$F1" >"$TMP/san.log" 2>&1; then
  ok "dirty tree passes after sanitising"
else
  fail "sanitiser rejected a legitimate tree:"
  sed 's/^/    /' "$TMP/san.log" >&2
fi

# Removed:
for p in .git .idea .env .env.local package.json.bak npm-debug.log \
         node_modules/.cache .turbo node_modules/@types node_modules/typescript .next/cache; do
  if [ -e "$F1/$p" ]; then fail "not removed: $p"; else ok "removed: $p"; fi
done
# Kept — these are the runtime, the sanitiser must not touch them:
for p in .next/BUILD_ID .next/static/chunk.js node_modules/next/package.json \
         node_modules/sharp/lib.node docker/migrate.mjs docker/healthcheck.mjs \
         worker-dist/queue.js public/uploads .env.example; do
  if [ -e "$F1/$p" ]; then ok "kept: $p"; else fail "sanitiser removed a runtime file: $p"; fi
done

# ── fixture: sources in the artefact → non-zero, and the run is not silent ─
F2="$TMP/withsrc"; make_dirty "$F2"
mkdir -p "$F2/src"; echo 'export const a=1' > "$F2/src/a.tsx"
if bash "$SAN" "$F2" >"$TMP/src.log" 2>&1; then
  fail "a tree with src/a.tsx was accepted"
else
  ok "src/a.tsx → exit non-zero"
fi
grep -q 'FAIL: source' "$TMP/src.log" && ok "rejection names the reason" \
  || fail "rejection output does not name the source problem"

# ── fixture: secret-shaped string survives the file deletions → non-zero ───
F3="$TMP/withsecret"; make_dirty "$F3"
P_GITLAB="gl""pat-"
printf 'const t="%s%s";\n' "$P_GITLAB" "aaaaaaaaaaaaaaaaaaaaaaaa" > "$F3/worker-dist/leak.js"
if bash "$SAN" "$F3" >"$TMP/secret.log" 2>&1; then
  fail "a token-shaped string was accepted"
else
  ok "token-shaped string → exit non-zero"
fi
grep -q 'FAIL: secret-shaped strings' "$TMP/secret.log" && ok "rejection names the secret finding" \
  || fail "rejection output does not name the secret problem"

# The sanitiser's own source must carry no raw token literal.
if grep -q "$P_GITLAB" "$SAN"; then fail "sanitiser contains a raw token literal"; else ok "sanitiser source carries no raw token literal"; fi

# ── fixture: a genuine vendor tree is NOT rejected ────────────────────────
# The release artefact legitimately carries: the compiled .next output,
# third-party node_modules (with their .d.ts), workspace packages under
# packages/ (storefront-template-runtime is published source-consumed) and the
# runtime *.config.ts. Those must pass; a loose source file must not.
F5="$TMP/vendor"; make_dirty "$F5"
mkdir -p "$F5/packages/storefront-kit/src/components" "$F5/.next/types" \
         "$F5/node_modules/pretty-format/build"
echo 'export const A=()=>(null)'      > "$F5/packages/storefront-kit/src/components/A.tsx"
echo 'export const b=1'              > "$F5/packages/storefront-kit/src/index.ts"
echo 'declare const x:number'        > "$F5/node_modules/pretty-format/build/index.d.ts"
echo 'declare const r:string[]'      > "$F5/.next/types/routes.d.ts"
echo 'export default {}'             > "$F5/next.config.ts"
echo 'export default {}'             > "$F5/drizzle.config.ts"
echo 'console.log(1)'                > "$F5/packages/storefront-kit/src/index.jsx"
if bash "$SAN" "$F5" >"$TMP/vendor.log" 2>&1; then
  ok "vendor tree with packages/, .d.ts and *.config.ts is accepted"
else
  fail "sanitiser rejected a legitimate vendor release tree:"
  sed 's/^/    /' "$TMP/vendor.log" >&2
fi
for p in packages/storefront-kit/src/components/A.tsx next.config.ts .next/types/routes.d.ts; do
  [ -e "$F5/$p" ] && ok "kept: $p" || fail "removed a runtime file: $p"
done
# A loose source file outside the allowlisted areas is still refused.
mkdir -p "$F5/scripts"; echo 'export const c=1' > "$F5/scripts/leak.ts"
bash "$SAN" "$F5" >"$TMP/vendor-leak.log" 2>&1 \
  && fail "a loose app source outside the runtime areas was accepted" \
  || ok "loose app source outside runtime areas → still refused"

# ── dry run: reports, deletes nothing ─────────────────────────────────────
F4="$TMP/dry"; make_dirty "$F4"
bash "$SAN" --dry-run "$F4" >"$TMP/dry.log" 2>&1
[ -e "$F4/.env" ] && [ -e "$F4/.git" ] && ok "--dry-run keeps the tree intact" \
  || fail "--dry-run deleted files"
grep -q 'would remove' "$TMP/dry.log" && ok "--dry-run reports planned removals" \
  || fail "--dry-run printed no plan"

# ── usage errors ──────────────────────────────────────────────────────────
bash "$SAN" >/dev/null 2>&1; [ $? -eq 2 ] && ok "no argument → exit 2" || fail "no argument must exit 2"
bash "$SAN" /nonexistent-dir >/dev/null 2>&1; [ $? -eq 1 ] && ok "missing dir → exit 1" \
  || fail "missing directory must exit 1"

# ── the build script really calls it (single point of truth) ──────────────
grep -q 'sanitize-artifact.sh' "$REPO_DIR/scripts/ci-build-local.sh" \
  && ok "ci-build-local.sh calls the sanitiser" || fail "build script skips the sanitiser"
grep -q 'sanitize-artifact.sh' "$REPO_DIR/.github/workflows/build-distroless.yml" \
  && ok "the workflow calls the sanitiser" || fail "workflow skips the sanitiser"

finish