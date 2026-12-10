#!/usr/bin/env bash
# T-01 — docker-compose.distroless.yml structure (spec #1).
# Compiles with `docker compose config` and has the expected hardening model.
. "$(dirname "$0")/_lib.sh"

have docker || { echo "FAIL: docker is not installed" >&2; exit 1; }

RENDER_FILE=$(mktemp); trap 'rm -f "$RENDER_FILE"' EXIT

# Compose interpolation requires the three secrets (:? guards in the file).
# The caddy service lives behind the `tls` profile, so enable it to see the
# full model (`docker compose config` skips profile-gated services otherwise).
if ! POSTGRES_PASSWORD=test AUTH_SECRET=testsecret CONNECTOR_ENCRYPTION_KEY=testkey \
     COMPOSE_PROFILES=tls \
     docker compose -f "$COMPOSE_FILE" config --format json >"$RENDER_FILE" 2>"$RENDER_FILE.err"; then
  fail "compose config does not compile:"
  sed 's/^/    /' "$RENDER_FILE.err" >&2
  rm -f "$RENDER_FILE.err"
  finish
fi
rm -f "$RENDER_FILE.err"
ok "compose file compiles"

# Small JSON reader: print one nested value, or nothing.
jget() {
  python3 - "$RENDER_FILE" "$@" <<'PY'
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

# 1. Exactly the five expected services (caddy via the tls profile).
PROFILES=$(POSTGRES_PASSWORD=test AUTH_SECRET=testsecret CONNECTOR_ENCRYPTION_KEY=testkey \
  docker compose -f "$COMPOSE_FILE" config --profiles 2>/dev/null | tr '\n' ' ')
case "$PROFILES" in
  *tls*) ok "tls profile declared for caddy" ;;
  *) fail "no tls profile: caddy would not be part of the model" ;;
esac

SERVICES=$(jget services | python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))' 2>/dev/null)
if [ "$SERVICES" = "app caddy db migrate valkey" ]; then
  ok "services are exactly {db,valkey,migrate,app,caddy}"
else
  fail "unexpected service set: '$SERVICES'"
fi

# 2. app publishes only on the APP_BIND loopback default.
PORTS=$(jget services.app.ports)
python3 - "$RENDER_FILE" <<'PY' || fail "app ports are not loopback-bound / not 127.0.0.1:3000 -> 3000"
import json, sys
app = json.load(open(sys.argv[1]))["services"]["app"]
ports = app.get("ports") or []
if len(ports) != 1:
    sys.exit(1)
p = ports[0]
if str(p.get("host_ip")) != "127.0.0.1" or int(p.get("published")) != 3000 or int(p.get("target")) != 3000:
    sys.exit(1)
PY
ok "app is published only on 127.0.0.1:3000 (APP_BIND default)"

# 3. app waits for the one-shot migrate service to finish successfully.
DEP=$(jget services.app.depends_on)
case "$DEP" in
  *'"migrate": {"condition": "service_completed_successfully"'*) ok "depends_on.migrate = service_completed_successfully" ;;
  *) fail "depends_on.migrate is not service_completed_successfully: $DEP" ;;
esac

# 4. Migration actually runs through the same image with the node entrypoint.
MIG_EP=$(jget services.migrate.entrypoint)
if [ "$MIG_EP" = '["/nodejs/bin/node", "/app/docker/migrate.mjs"]' ]; then
  ok "migrate runs /nodejs/bin/node /app/docker/migrate.mjs"
else
  fail "unexpected migrate entrypoint: $MIG_EP"
fi

# 5. Container hardening on app.
CAP=$(jget services.app.cap_drop)
[ "$CAP" = '["ALL"]' ] && ok "cap_drop: [ALL]" || fail "cap_drop is not [ALL]: $CAP"

SEC=$(jget services.app.security_opt)
case "$SEC" in
  *no-new-privileges*) ok "no-new-privileges:true" ;;
  *) fail "security_opt lacks no-new-privileges: $SEC" ;;
esac

TMPFS=$(jget services.app.tmpfs)
case "$TMPFS" in
  */tmp*) ok "tmpfs /tmp present" ;;
  *) fail "tmpfs /tmp missing: $TMPFS" ;;
esac

INIT=$(jget services.app.init)
[ "$INIT" = "true" ] && ok "init: true" || fail "init is not true: $INIT"

# 5b. Graceful stop: 10 s default ends in SIGKILL mid-job.
GRACE=$(jget services.app.stop_grace_period)
[ "$GRACE" = '"45s"' ] && ok "stop_grace_period: 45s" || fail "stop_grace_period is not 45s: $GRACE"

# 6. No anonymous /tmp volume duplicating the tmpfs mount point.
ANON=$(jget services.app.volumes)
case "$ANON" in
  *'{"type": "volume", "target": "/tmp"'*) fail "anonymous volume mounted at /tmp clashes with tmpfs" ;;
  *) ok "no anonymous volume at /tmp" ;;
esac

# 7. App healthcheck is a CMD array calling node, not a shell string.
python3 - "$RENDER_FILE" <<'PY' || fail "app healthcheck is not a CMD array with /nodejs/bin/node"
import json, sys
hc = json.load(open(sys.argv[1]))["services"]["app"]["healthcheck"]
test = hc.get("test")
if not isinstance(test, list) or len(test) < 3:
    sys.exit(1)
if test[0] != "CMD":
    sys.exit(1)
if "/nodejs/bin/node" not in test:
    sys.exit(1)
PY
ok "healthcheck is CMD [\"/nodejs/bin/node\", ...] (no shell form)"

finish