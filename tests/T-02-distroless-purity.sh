#!/usr/bin/env bash
# T-02 — distroless purity of Dockerfile.image and Dockerfile.tree (spec #1).
# Final stage must contain no shell, run as 65532, and exec node directly.
. "$(dirname "$0")/_lib.sh"

check_dockerfile() {
  local file=$1 base name
  base=$(basename "$file")
  [ -f "$file" ] || { fail "$base: missing"; return; }

  # Walk the file, keep only the final stage, and assert its properties.
  python3 - "$file" <<'PY'
import re, sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()

# Split into stages at FROM lines (ignoring ARG/comments), honoring line
# continuations so a continued RUN is not mistaken for a new instruction.
stages, current, instr = [], None, None
buf = []

def flush():
    global instr, buf
    if instr is not None and current is not None:
        current.append((instr, " ".join(buf)))
    instr, buf = None, []

for raw in lines:
    line = raw.rstrip()
    stripped = line.strip()
    if instr is not None:
        # inside a continued instruction
        chunk = stripped[:-1] if stripped.endswith("\\") else stripped
        buf.append(chunk)
        if stripped.endswith("\\"):
            continue
        flush()
        continue
    if stripped.startswith("#") or not stripped:
        continue
    m = re.match(r"(?i)^(FROM|RUN|SHELL|USER|ENTRYPOINT|CMD|COPY|ADD|WORKDIR|ENV|EXPOSE|HEALTHCHECK|ARG|LABEL)\b\s*(.*)$", stripped)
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
        # Global ARGs before the first FROM: not part of any stage.
        continue
    if rest.endswith("\\"):
        instr, buf = op, [rest[:-1]]
        continue
    current.append((op, rest))
flush()
if current is not None:
    stages.append(current)

if not stages:
    print("no FROM stage found")
    sys.exit(1)

final = stages[-1]
frm = final[0][1]
if "distroless" not in frm.lower():
    print(f"final FROM is not distroless: {frm}")
    sys.exit(1)

ops = [op for op, _ in final[1:]]
for forbidden in ("RUN", "SHELL"):
    if forbidden in ops:
        print(f"final stage contains {forbidden}")
        sys.exit(1)

body = final[1:]
def values(op):
    return [v for o, v in body if o == op]

chown = [v for v in values("COPY") + values("ADD") if "--chown=65532" in v]
if not chown:
    print("no COPY --chown=65532[:(uid|gid)] in final stage")
    sys.exit(1)

users = values("USER")
if not users or users[-1].split(":")[0].strip() != "65532":
    print(f"final USER is not 65532: {users}")
    sys.exit(1)

eps = values("ENTRYPOINT")
if not eps:
    print("no ENTRYPOINT in final stage")
    sys.exit(1)
ep = eps[-1]
if "/bin/sh" in ep or " sh -c" in ep:
    print(f"ENTRYPOINT goes through a shell: {ep}")
    sys.exit(1)
# Exec form must be the JSON array starting with node.
if not ep.lstrip().startswith("["):
    print(f"ENTRYPOINT is not exec (JSON) form: {ep}")
    sys.exit(1)
if "/nodejs/bin/node" not in ep:
    print(f"ENTRYPOINT does not exec /nodejs/bin/node: {ep}")
    sys.exit(1)
print(f"final stage ok ({len(body)} instructions, FROM {frm})")
PY
  if [ $? -eq 0 ]; then ok "$base final stage is distroless-clean"; else fail "$base failed the distroless check"; fi
}

check_dockerfile "$REPO_DIR/Dockerfile.image"
check_dockerfile "$REPO_DIR/Dockerfile.tree"

# glibc safety: the collector must exclude both merged-usr prefixes, standard
# C++/GCC runtimes already present in the base, and refuse a source libc that
# is newer than the base loader (that combination kills the container at
# startup, long after a green build).
for df in Dockerfile.image Dockerfile.tree; do
  f="$REPO_DIR/$df"
  if grep -qE 'grep -vE .*\^\(/lib/\|/usr/lib/\)x86_64-linux-gnu/' "$f"; then
    ok "$df: glibc filter covers /lib and /usr/lib"
  else
    fail "$df: glibc filter does not cover the merged-usr /lib path"
  fi
  grep -qF 'libstdc' "$f" && grep -qF 'libgcc_s' "$f" \
    && ok "$df: libstdc++/libgcc_s stay out of the copy" \
    || fail "$df: libstdc++/libgcc_s are copied over the base libraries"
  grep -q 'glibc mismatch' "$f" && ok "$df: collector guards the glibc version" \
    || fail "$df: no guard that the source glibc is not newer than the base"
done

# Pinned base: every FROM must carry an index digest, not just a tag.
for df in Dockerfile.image Dockerfile.tree; do
  f="$REPO_DIR/$df"
  base=$(grep -E '^ARG DISTROLESS_BASE=' "$f" | head -n1)
  case "$base" in
    *@sha256:*) ok "$df: distroless base pinned by digest" ;;
    *) fail "$df: DISTROLESS_BASE is not pinned by @sha256" ;;
  esac
  if grep -qE '^FROM \$\{DISTROLESS_BASE\}:' "$f"; then
    fail "$df: a FROM appends a tag to DISTROLESS_BASE (cannot combine tag with digest)"
  else
    ok "$df: FROM uses DISTROLESS_BASE verbatim"
  fi
done
if grep -qE '^ARG BUILD_BASE=.*@sha256:' "$REPO_DIR/Dockerfile.tree"; then
  ok "Dockerfile.tree: build base pinned by digest"
else
  fail "Dockerfile.tree: BUILD_BASE is not pinned by @sha256"
fi

# hadolint only when it is actually installed (optional per spec).
if have hadolint; then
  for f in "$REPO_DIR/Dockerfile.image" "$REPO_DIR/Dockerfile.tree"; do
    if hadolint "$f"; then ok "hadolint $(basename "$f")"; else fail "hadolint reported issues in $(basename "$f")"; fi
  done
else
  skip "hadolint not installed on this host (lint skipped)"
fi

# No shell interpreter may be reachable as a package install or apt call.
if grep -qE '^\s*(RUN|SHELL).*\b(apt-get|apk add|dnf|yum|microdnf)\b' \
     <(python3 - "$REPO_DIR/Dockerfile.image" <<'PY'
import re, sys
for raw in open(sys.argv[1], encoding="utf-8"):
    s = raw.strip()
    if s and not s.startswith("#") and re.match(r"(?i)^(FROM|RUN|SHELL)\b", s):
        print(s)
PY
); then
  fail "Dockerfile.image installs packages inside a RUN (should stay a pure copy)"
else
  ok "Dockerfile.image does not install packages"
fi

finish