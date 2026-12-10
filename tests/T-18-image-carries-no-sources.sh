#!/usr/bin/env bash
# T-18 — the published image must not carry sources (spec #1).
#
# Tree mode always stripped source maps; image mode copied /app verbatim, so a
# "no application source inside the container" image could ship the whole src/
# tree inside .map `sourcesContent`. Three pieces prove the fix, all static
# here (the live walk runs in scripts/ci-build-local.sh on a real build):
#   1. Dockerfile.image builds the final stage from a cleaned stage;
#   2. that stage removes maps, caches, VCS data and .env files;
#   3. docker/image-invariant.mjs walks /app and fails on any leftover.
. "$(dirname "$0")/_lib.sh"

DI="$REPO_DIR/Dockerfile.image"
INV="$REPO_DIR/docker/image-invariant.mjs"
CI="$REPO_DIR/scripts/ci-build-local.sh"

[ -f "$DI" ] || { fail "Dockerfile.image is missing"; finish; }
[ -f "$INV" ] || { fail "docker/image-invariant.mjs is missing"; finish; }
[ -f "$CI" ] || { fail "scripts/ci-build-local.sh is missing"; finish; }

# 1. The final stage copies /app from a stage that cleaned it, never from src.
if grep -qE '^FROM .* AS cleaned' "$DI"; then
  ok "Dockerfile.image declares a cleaned stage"
else
  fail "Dockerfile.image has no 'AS cleaned' stage"
fi
if grep -qE '^COPY --from=cleaned .*/app /app' "$DI"; then
  ok "the final stage copies /app from cleaned"
else
  fail "the final stage must copy /app from cleaned, not from the vendor image"
fi
if grep -qE '^COPY --from=src .*/app /app' "$DI"; then
  fail "the final stage still copies /app straight from src (uncleaned)"
fi

# 2. The cleaned stage removes maps, caches, VCS data and .env files.
#    Read only the cleaned stage: another stage must not satisfy these checks.
python3 - "$DI" <<'PY' || fail "the cleaned stage does not strip the forbidden files"
import re, sys

lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
stages, current, buf, instr = [], None, [], None

def flush():
    global instr, buf
    if instr is not None and current is not None:
        current.append((instr, " ".join(buf)))
    instr, buf = None, []

for raw in lines:
    s = raw.strip()
    if instr is not None:
        chunk = s[:-1] if s.endswith("\\") else s
        buf.append(chunk)
        if s.endswith("\\"):
            continue
        flush()
        continue
    if not s or s.startswith("#"):
        continue
    m = re.match(r"(?i)^(FROM|RUN|COPY|USER|WORKDIR|ENV|ARG)\b\s*(.*)$", s)
    if not m:
        continue
    op, rest = m.group(1).upper(), m.group(2)
    if op == "FROM":
        flush()
        if current is not None:
            stages.append(current)
        current = [("FROM", rest)]
        continue
    if current is None:
        continue
    if rest.endswith("\\"):
        instr, buf = op, [rest[:-1]]
        continue
    current.append((op, rest))
flush()
if current is not None:
    stages.append(current)

cleaned = [st for st in stages if "cleaned" in st[0][1]]
if not cleaned:
    print("no cleaned stage")
    sys.exit(1)
body = " ".join(v for op, v in cleaned[0] if op == "RUN")
required = [
    (r"find /app .*-name '\*\.map' -delete", "*.map deletion"),
    (r"/app/\.next/cache", ".next/cache removal"),
    (r"/app/node_modules/\.cache", "node_modules/.cache removal"),
    (r"/app/\.git\b", ".git removal"),
    (r"-name '\.env'", ".env removal"),
]
missing = [label for rx, label in required if not re.search(rx, body)]
if missing:
    print("missing from the cleaned stage: " + ", ".join(missing))
    sys.exit(1)
print("cleaned stage strips maps, caches, VCS data and .env files")
PY

# 3. The invariant script refuses each forbidden class and the build runs it.
for pat in "source map" "environment file" "VCS directory" "application source"; do
  grep -q "$pat" "$INV" && ok "invariant rejects $pat" || fail "invariant does not handle $pat"
done
grep -q 'process.exit(1)' "$INV" && ok "invariant exits non-zero on a violation" \
  || fail "invariant must fail the run"
grep -q 'docker/image-invariant.mjs' "$CI" && grep -q 'image-invariant.mjs' "$CI" \
  && ok "the build script runs the image invariant" \
  || fail "scripts/ci-build-local.sh must run the image-level invariant"
grep -q 'image-level invariant failed' "$CI" && ok "a violation fails the build" \
  || fail "the build script must die on an invariant violation"

# 4. T-04's allowlist must admit the new ops script and .dockerignore, or the
#    suite reports the fix itself as an unexpected path.
T04="$REPO_DIR/tests/T-04-no-sources.sh"
if grep -q 'image-invariant' "$T04"; then
  ok "T-04 allowlists docker/image-invariant.mjs"
else
  fail "T-04 would reject docker/image-invariant.mjs (allowlist not updated)"
fi

finish