#!/usr/bin/env bash
# T-03 — no credentials committed anywhere in the repo (spec #1).
#
# The scanner must not match its own literals: the patterns are assembled at
# run time from separate string pieces ('gl'"'"'pat-'"'"' etc.), so what is
# written on disk never equals a real token. Nothing is echoed with -e.
. "$(dirname "$0")/_lib.sh"

cd "$REPO_DIR" || exit 1

# Build the patterns from concatenated fragments.
P_GITLAB="gl""pat-"
P_HEADER="PRIVATE""-TOKEN"
P_BEARER="Bear""er ""[A-Za-z0-9._~+/-]"
P_KEY="BEGIN ""(RSA |EC |OPENSSH |PGP )?PRIVATE ""KEY"
PATTERN="(${P_GITLAB}[A-Za-z0-9_-]{20,}|${P_HEADER}[:=]|${P_BEARER}{16,}|${P_KEY})"

HITS=$(grep -REnI --exclude-dir=.git --exclude-dir=.idea \
        -e "$P_HEADER" -e "$P_BEARER" -e "$P_KEY" -e "${P_GITLAB}[A-Za-z0-9_-]{20,}" \
        . 2>/dev/null)

if [ -n "$HITS" ]; then
  fail "potential credentials found:"
  printf '%s\n' "$HITS" | sed 's/^/    /' >&2
  finish
fi
ok "no token/header/private-key patterns in the tree"

# The scanner's own source must not contain a raw literal either.
if grep -q "$P_GITLAB" "$0"; then
  fail "the scanner contains a raw token literal (self-match)"
else
  ok "scanner source carries no raw token literal"
fi

# .env (real secrets) must never be present in a shipped tree nor tracked.
if [ -e .env ]; then
  fail "a real .env file is present in the repo"
elif git -C "$REPO_DIR" ls-files --error-unmatch .env >/dev/null 2>&1; then
  fail ".env is tracked by git"
else
  ok "no .env file and nothing tracked under that name"
fi

# .env.example holds placeholders only: no value may look like a real secret.
if [ -f .env.example ]; then
  if grep -qE '^(AUTH_SECRET|CONNECTOR_ENCRYPTION_KEY|POSTGRES_PASSWORD|ADMIN_INITIAL_PASSWORD)=.{16,}' .env.example; then
    fail ".env.example appears to carry real secret values"
  else
    ok ".env.example holds placeholders"
  fi
fi

finish
