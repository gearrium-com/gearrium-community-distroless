#!/usr/bin/env bash
# Build the distroless Community image from an unpacked vendor release bundle,
# then install the one-node stand. Two inputs are supported:
#
#   ./install-distroless.sh --tar codedocs-community-<sha>.tar [--sha256 <digest>]
#       The vendor release tarball (image.tar.gz + compose + .env.example).
#       Loads the image, converts it to distroless, starts the stand. Pass the
#       published sha256 to have the bundle verified before anything is loaded.
#
#   ./install-distroless.sh --src-dir /path/to/compiled-tree
#       A compiled release tree (the artifact layout of a self-hosted deploy:
#       .next, node_modules, worker-dist, public, ...). No vendor Docker image.
#
# Both modes produce the same runtime: distroless Node 24, UID 65532, no shell.
# After the first run: the admin login and generated secrets are in .env.
set -euo pipefail
cd "$(dirname "$0")"

TAR=""; SRC=""; PORT=""; URL=""; SHA=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tar)     TAR="$2"; shift 2 ;;
    --src-dir) SRC="$2"; shift 2 ;;
    --sha256)  SHA="$2"; shift 2 ;;
    --port)    PORT="$2"; shift 2 ;;
    --url)     URL="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
done

# Argument validation comes first: a bad invocation is a usage error (exit 2),
# not an environment problem. It also keeps `--help` and a bare run free of
# side effects on a host without Docker.
if [[ -z "$TAR" && -z "$SRC" ]]; then
  echo "✗ pass --tar <release.tar> or --src-dir <compiled-tree> (see --help)" >&2
  exit 2
fi
if [[ -n "$TAR" && -n "$SRC" ]]; then
  echo "✗ pass exactly one of --tar / --src-dir (see --help)" >&2
  exit 2
fi
if [[ -n "$SHA" && -z "$TAR" ]]; then
  echo "✗ --sha256 only applies to --tar (a compiled tree has no published digest)" >&2
  exit 2
fi
if [[ -n "$SHA" && ! "$SHA" =~ ^[0-9a-f]{64}$ ]]; then
  echo "✗ --sha256 must be 64 lowercase hex characters" >&2
  exit 2
fi

command -v docker >/dev/null || { echo "✗ docker is not installed" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "✗ the docker compose plugin is required" >&2; exit 1; }
command -v openssl >/dev/null || { echo "✗ openssl is required to generate secrets" >&2; exit 1; }
IMAGE="gearrium-community:distroless"

build_from_tar() {
  [[ -f "$TAR" ]] || { echo "✗ no such tarball: $TAR" >&2; exit 1; }
  if [[ -n "$SHA" ]]; then
    echo "▸ verifying the bundle checksum"
    printf '%s  %s\n' "$SHA" "$TAR" | sha256sum -c - || exit 1
  else
    echo "▸ no --sha256 given: recording the digest instead of verifying it"
    echo "  sha256: $(sha256sum "$TAR" | awk '{print $1}')"
  fi
  echo "▸ unpacking the release bundle"
  WORK=$(mktemp -d)
  tar xf "$TAR" -C "$WORK"
  INNER=$(find "$WORK" -maxdepth 2 -name image.tar.gz | head -n1)
  [[ -n "$INNER" ]] || { echo "✗ image.tar.gz not found inside the bundle" >&2; rm -rf "$WORK"; exit 1; }
  echo "▸ loading the vendor image"
  LOADED=$(docker load -i "$INNER" | sed -n 's/^Loaded image: //p' | tail -n1)
  [[ -n "$LOADED" ]] || { echo "✗ image.tar.gz did not load an image" >&2; rm -rf "$WORK"; exit 1; }
  echo "▸ converting to distroless (source: $LOADED)"
  docker build -f Dockerfile.image --build-arg SOURCE_IMAGE="$LOADED" -t "$IMAGE" .
  rm -rf "$WORK"
}

build_from_tree() {
  [[ -d "$SRC/.next" && -d "$SRC/node_modules" ]] \
    || { echo "✗ $SRC does not look like a compiled release tree (.next + node_modules required)" >&2; exit 1; }
  echo "▸ building distroless from the compiled tree: $SRC"
  # Attestation manifests break older registries when the image is pushed
  # later; a stand does not need them.
  docker buildx build -f Dockerfile.tree \
    --build-context app="$SRC" --build-context tools=docker \
    --provenance=false --sbom=false \
    -t "$IMAGE" --load .
}

if [[ -n "$TAR" ]]; then build_from_tar; elif [[ -n "$SRC" ]]; then build_from_tree
else echo "✗ pass --tar <release.tar> or --src-dir <compiled-tree> (see --help)" >&2; exit 2; fi

# ── .env with generated secrets (never rotated by re-runs) ───────────────────
if [[ ! -f .env ]]; then
  cp .env.example .env
  chmod 600 .env
  # Do NOT source .env here: `set -a` would export the still-empty secret values
  # and the process environment wins over --env-file, so compose would abort on
  # the empty ${VAR:?} guards.
  sed -i "s|^AUTH_SECRET=.*|AUTH_SECRET=$(openssl rand -base64 48 | tr -d '\n')|" .env
  sed -i "s|^CONNECTOR_ENCRYPTION_KEY=.*|CONNECTOR_ENCRYPTION_KEY=$(openssl rand -base64 32 | tr -d '\n')|" .env
  sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$(openssl rand -hex 24)|" .env
  sed -i "s|^ADMIN_INITIAL_PASSWORD=.*|ADMIN_INITIAL_PASSWORD=$(openssl rand -base64 18 | tr -d '/+=\n')|" .env
  echo "▸ wrote .env with generated secrets (back this file up)"
fi
[[ -z "$PORT" ]] || sed -i "s|^APP_PORT=.*|APP_PORT=$PORT|" .env
if [[ -n "$URL" ]]; then sed -i "s|^PUBLIC_APP_URL=.*|PUBLIC_APP_URL=$URL|" .env; fi

echo "▸ starting the stand"
docker compose -f docker-compose.distroless.yml --env-file .env up -d

APP_PORT=$(sed -n 's/^APP_PORT=//p' .env)
echo -n "▸ waiting for the app (first start applies database migrations via the migrate service)"
for _ in $(seq 1 120); do
  if curl -fsS "http://127.0.0.1:${APP_PORT:-3000}/api/health" >/dev/null 2>&1; then
    echo
    echo "✓ running at $(sed -n 's/^PUBLIC_APP_URL=//p' .env)"
    echo "  login:    admin"
    echo "  password: $(sed -n 's/^ADMIN_INITIAL_PASSWORD=//p' .env)   (change it after signing in)"
    echo "  edition check (must be 404 for Community):"
    echo "    curl -s -o /dev/null -w '%{http_code}\n' -X POST http://127.0.0.1:${APP_PORT:-3000}/api/projects/1/builder-token"
    exit 0
  fi
  echo -n "."; sleep 3
done
echo
echo "✗ the app did not become healthy in 6 minutes — see: docker compose -f docker-compose.distroless.yml logs" >&2
exit 1
