#!/usr/bin/env bash
# T-05 — install-distroless.sh is syntactically valid and --help is inert.
# The probe runs in a throwaway copy so the real tree is never touched
# (spec #1). Exit 0 = pass.
. "$(dirname "$0")/_lib.sh"

INSTALLER="$REPO_DIR/install-distroless.sh"
[ -f "$INSTALLER" ] || { echo "FAIL: install-distroless.sh is missing" >&2; exit 1; }

# 1. Syntax.
if bash -n "$INSTALLER"; then ok "bash -n passes"; else fail "bash -n reported a syntax error"; fi

# 2. --help in an isolated copy: exit 0, prints usage, writes nothing.
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cp -a "$REPO_DIR/." "$WORK/" 2>/dev/null
rm -rf "$WORK/.git" "$WORK/.env" "$WORK/.env.tmp"

BEFORE=$(cd "$WORK" && find . -type f ! -name '.env' -printf '%p\n' | sort | xargs -r stat -c '%n %Y %s' 2>/dev/null)

set +e
HELP_OUT=$(cd "$WORK" && ./install-distroless.sh --help 2>&1)
HELP_RC=$?
set -e

[ "$HELP_RC" -eq 0 ] && ok "--help exits 0" || fail "--help exited $HELP_RC"
case "$HELP_OUT" in
  *--tar*--src-dir*) ok "--help prints the usage block (--tar / --src-dir)" ;;
  *) fail "--help does not print usage: $(printf '%s' "$HELP_OUT" | head -3 | tr '\n' ' ')" ;;
esac

if [ -e "$WORK/.env" ]; then
  fail "--help created .env (must be inert)"
else
  ok "--help did not create .env"
fi

AFTER=$(cd "$WORK" && find . -type f ! -name '.env' -printf '%p\n' | sort | xargs -r stat -c '%n %Y %s' 2>/dev/null)
if [ "$BEFORE" = "$AFTER" ]; then
  ok "--help left every file's mtime and size untouched"
else
  fail "--help modified files:"
  diff <(printf '%s\n' "$BEFORE") <(printf '%s\n' "$AFTER") | sed 's/^/    /' >&2
fi

# 3. Bad flag is rejected (still inert, exit 2).
set +e
(cd "$WORK" && ./install-distroless.sh --nope >/dev/null 2>&1)
BAD_RC=$?
set -e
[ "$BAD_RC" -eq 2 ] && ok "unknown flag exits 2" || fail "unknown flag exited $BAD_RC (want 2)"

# 4. Called with no mode it refuses without starting anything.
set +e
NOARG_OUT=$(cd "$WORK" && ./install-distroless.sh 2>&1)
NOARG_RC=$?
set -e
[ "$NOARG_RC" -eq 2 ] && ok "no-arg run refuses with exit 2" || fail "no-arg run exited $NOARG_RC (want 2)"
[ -e "$WORK/.env" ] && fail "no-arg run created .env" || ok "no-arg run created no .env"

# 5. The installer never invokes a package manager / shell in the container.
if grep -qE '(\bexec .*/bin/sh|\bapk add\b|\bapt-get install\b)' "$INSTALLER"; then
  fail "installer references a shell/package manager (distroless premise broken)"
else
  ok "installer keeps the distroless premise (no shell/apt inside the image)"
fi

finish