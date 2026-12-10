#!/usr/bin/env bash
# T-10 — docker-compose.ghcr.yml is a pull-mode twin of the local build stand
# (spec #1).
#
# Pull mode must not drift from the hardened model: the same five services,
# the same gating, the same loopback bind, cap_drop, tmpfs, init and probe —
# with only the image source changed to the published GHCR path.
. "$(dirname "$0")/_lib.sh"

have docker || { echo "FAIL: docker is not installed" >&2; exit 1; }

GHCR="$REPO_DIR/docker-compose.ghcr.yml"
LOCAL="$COMPOSE_FILE"

[ -f "$GHCR" ] || { fail "docker-compose.ghcr.yml is missing"; finish; }
[ -f "$LOCAL" ] || { fail "docker-compose.distroless.yml is missing (needed for the twin check)"; finish; }

RENDER=$(mktemp); LOCALR=$(mktemp)
trap 'rm -f "$RENDER" "$LOCALR" "$RENDER.err"' EXIT

render() { # render <file> <out>
  POSTGRES_PASSWORD=test AUTH_SECRET=testsecret CONNECTOR_ENCRYPTION_KEY=testkey \
  COMPOSE_PROFILES=tls \
  docker compose -f "$1" config --format json >"$2" 2>"$2.err"
}

if ! render "$GHCR" "$RENDER"; then
  fail "docker-compose.ghcr.yml does not compile:"
  sed 's/^/    /' "$RENDER.err" >&2
  finish
fi
ok "docker-compose.ghcr.yml compiles (tls profile enabled)"
if render "$LOCAL" "$LOCALR"; then ok "the local build compose still compiles"; else fail "docker-compose.distroless.yml no longer compiles"; finish; fi

jget() { # jget <file> <dotted.path>
  python3 - "$@" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
node = data
for key in sys.argv[2].split('.'):
    if not isinstance(node, dict) or key not in node:
        sys.exit(0)
    node = node[key]
print(json.dumps(node, sort_keys=True))
PY
}

# 1. Same service set as the build stand.
SERVICES=$(jget "$RENDER" services | python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))' 2>/dev/null)
if [ "$SERVICES" = "app caddy db migrate valkey" ]; then
  ok "services are exactly {db,valkey,migrate,app,caddy}"
else
  fail "unexpected service set: '$SERVICES'"
fi

# 2. app and migrate pull the published GHCR image AND the same tag reference.
for svc in app migrate; do
  IMG=$(jget "$RENDER" "services.$svc.image" | tr -d '"')
  case "$IMG" in
    ghcr.io/gearrium-com/*) ok "$svc image: $IMG" ;;
    *) fail "$svc must pull ghcr.io/gearrium-com/…, got '$IMG'" ;;
  esac
done
IMGTAGS=$(python3 - "$RENDER" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))["services"]
print(d["app"]["image"], d["migrate"]["image"])
PY
)
[ "$(printf '%s\n' "$IMGTAGS" | sort -u | wc -l)" -eq 1 ] \
  && ok "app and migrate share one image reference" || fail "app and migrate diverge on the image"
printf '%s\n' "$IMGTAGS" | grep -q '\${GEARRIUM_VERSION:-latest-community}' \
  && fail "the version default did not interpolate (still raw \${…})" \
  || printf '%s\n' "$IMGTAGS" | grep -q 'latest-community' \
     && ok "default tag is latest-community (never bare latest)" \
     || fail "default tag must be latest-community"

# 3. No build: section anywhere — pull mode never compiles.
if python3 - "$RENDER" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))["services"]
sys.exit(0 if any("build" in s for s in d.values()) else 1)
PY
then fail "pull-mode compose must not contain a build: section"; else ok "no build: sections (pure pull)"; fi

# 4. Hardening parity with the local stand, field by field.
parity() { # parity <service> <path> <expected-json> <label>
  local got; got=$(jget "$RENDER" "services.$1.$2")
  # Compare semantically: JSON whitespace must not decide a test result.
  if python3 -c 'import json,sys; sys.exit(0 if json.loads(sys.argv[1])==json.loads(sys.argv[2]) else 1)' \
       "${got:-null}" "$3" 2>/dev/null; then
    ok "$1: $4"
  else
    fail "$1: $4 — got ${got:-<none>} want $3"
  fi
}
parity app cap_drop '["ALL"]' "cap_drop ALL"
parity app security_opt '["no-new-privileges:true"]' "no-new-privileges"
parity app init 'true' "init true (PID 1 reaping)"
parity app tmpfs '["/tmp"]' "tmpfs /tmp"
parity app depends_on.migrate.condition '"service_completed_successfully"' "gated on migrate completion"
parity migrate restart '"no"' "migrate restart no"
parity app stop_grace_period '"45s"' "45s grace before SIGKILL (in-flight jobs)"
parity migrate entrypoint '["/nodejs/bin/node","/app/docker/migrate.mjs"]' "migrate via node entrypoint"

# 5. Loopback bind and the array-form healthcheck (a CMD-SHELL would not run
#    in the distroless image: no shell).
PORTS=$(jget "$RENDER" services.app.ports)
printf '%s' "$PORTS" | grep -q '"host_ip": "127.0.0.1"' \
  && ok "app publishes on 127.0.0.1 only" || fail "app must bind loopback: $PORTS"
HCTEST=$(jget "$RENDER" services.app.healthcheck.test)
case "$HCTEST" in
  *'"CMD-SHELL"'*) fail "app healthcheck is CMD-SHELL (needs a shell)" ;;
  *'/nodejs/bin/node'*) ok "app healthcheck is the exec-array node probe" ;;
  *) fail "unexpected app healthcheck: $HCTEST" ;;
esac

# 6. Parity diff against the local stand: only image-related keys may differ.
DIFF=$(python3 - "$RENDER" "$LOCALR" <<'PY'
import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:3])
def flat(node, prefix=""):
    out = {}
    if isinstance(node, dict):
        for k, v in node.items():
            out.update(flat(v, f"{prefix}.{k}" if prefix else k))
    elif isinstance(node, list):
        out[prefix] = json.dumps(node, sort_keys=True)
    else:
        out[prefix] = node
    return out
fa, fb = flat(a), flat(b)
diffs = sorted(k for k in set(fa) | set(fb) if fa.get(k) != fb.get(k))
print("\n".join(diffs))
PY
)
# Allowed drift: the project name (compose derives volume/network names from
# it) and the image reference of the two app services.
ALLOWED='^(name|networks\..*|volumes\.[^.]+\.name|x-image|services\.(app|migrate)\.image)$'
UNEXPECTED=$(printf '%s\n' "$DIFF" | grep -Ev "$ALLOWED" | grep -v '^$')
if [ -n "$UNEXPECTED" ]; then
  fail "pull-mode compose drifted from the local stand:"
  printf '%s\n' "$UNEXPECTED" | sed 's/^/    /' >&2
else
  ok "no drift vs docker-compose.distroless.yml except name and image"
fi

finish