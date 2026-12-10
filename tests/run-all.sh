#!/usr/bin/env bash
# Run every T-0X check in order; stop-free, exit 1 if any failed.
DIR=$(cd "$(dirname "$0")" && pwd)
rc=0
# T-0* are the stand checks, T-1*/T-2* the CI, packaging and export checks (spec #1).
for t in "$DIR"/T-0*.sh "$DIR"/T-1*.sh "$DIR"/T-2*.sh; do
  [ -f "$t" ] || continue
  printf '\n=== %s ===\n' "$(basename "$t")"
  if bash "$t"; then printf '→ PASS\n'; else printf '→ FAIL\n'; rc=1; fi
done
printf '\n=== overall: %s ===\n' "$([ $rc -eq 0 ] && echo PASS || echo FAIL)"
exit $rc
