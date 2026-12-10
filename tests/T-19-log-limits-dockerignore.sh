#!/usr/bin/env bash
# T-19 — a single-node stand must not fill its disk with logs (spec #1).
#
# json-file without rotation is the default driver: one noisy service and the
# host stops writing altogether. Both compose files must cap it, and the caps
# must be identical so pull mode is not a weaker twin.
. "$(dirname "$0")/_lib.sh"

LOCAL="$REPO_DIR/docker-compose.distroless.yml"
GHCR="$REPO_DIR/docker-compose.ghcr.yml"

[ -f "$LOCAL" ] || { fail "docker-compose.distroless.yml is missing"; finish; }
[ -f "$GHCR" ] || { fail "docker-compose.ghcr.yml is missing"; finish; }

# 1. An x-logging anchor with a bounded size and file count.
for f in "$LOCAL" "$GHCR"; do
  b=$(basename "$f")
  if grep -qE '^x-logging: &[A-Za-z]+' "$f"; then
    ok "$b: declares an x-logging anchor"
  else
    fail "$b: no x-logging anchor"
  fi
  grep -qE '^    max-size: "[0-9]+[mg]"' "$f" && ok "$b: max-size bounded" \
    || fail "$b: max-size missing or unquoted"
  grep -qE '^    max-file: "[0-9]+"' "$f" && ok "$b: max-file bounded" \
    || fail "$b: max-file missing"
done

# 2. Every service in both files applies it.
python3 - "$LOCAL" "$GHCR" <<'PY' || fail "a service does not use the log anchor"
import re, sys

bad = []
for path in sys.argv[1:]:
    text = open(path, encoding="utf-8").read()
    m = re.search(r"^x-logging: &([A-Za-z]+)", text, re.M)
    if not m:
        bad.append(f"{path}: no anchor name")
        continue
    name = m.group(1)
    body = text.split("\nservices:", 1)[-1]
    # Stop at the next top-level key (volumes:, networks:, …).
    body = re.split(r"\n(?! )(?=\S)", body, maxsplit=1)[0]
    # Top-level service keys are indented exactly two spaces.
    services = re.findall(r"^  ([a-z][a-z0-9_-]*):\s*$", body, re.M)
    for svc in services:
        block = re.search(rf"^  {svc}:\s*$(.*?)(?=^  [a-z]|\Z)", body, re.M | re.S)
        if not block:
            continue
        if f"logging: *{name}" not in block.group(1):
            bad.append(f"{path}: service {svc} has no logging anchor")
    if not services:
        bad.append(f"{path}: no services found")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY

# 3. .dockerignore keeps .git and .env out of the build context (P1-10).
DI="$REPO_DIR/.dockerignore"
if [ -f "$DI" ]; then
  ok ".dockerignore exists"
  for pat in '^\.git$' '^\.env$' '^\*\.tar$' '^\*\.tar\.gz$' '^tests/$' '^docs/$' '^\*\.md$'; do
    grep -qE "$pat" "$DI" && ok ".dockerignore: $pat" || fail ".dockerignore misses $pat"
  done
else
  fail "no .dockerignore: .git and .env leave the working directory for the daemon"
fi

finish