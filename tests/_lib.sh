#!/usr/bin/env bash
# Shared helpers for the T-0X static checks (spec #1).
# Every test is a plain bash script: exit 0 = pass, non-zero = fail.
set -uo pipefail

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=${REPO_DIR:-$(cd "$TESTS_DIR/.." && pwd)}
COMPOSE_FILE="$REPO_DIR/docker-compose.distroless.yml"

FAILS=0
fail() { printf 'FAIL: %s\n' "$*" >&2; FAILS=$((FAILS + 1)); }
ok()   { printf 'ok: %s\n' "$*"; }
skip() { printf 'SKIP: %s\n' "$*"; }
finish() {
  if [ "$FAILS" -ne 0 ]; then
    printf '\n%s check(s) failed\n' "$FAILS" >&2
    exit 1
  fi
  printf '\nPASS\n'
  exit 0
}

have() { command -v "$1" >/dev/null 2>&1; }
