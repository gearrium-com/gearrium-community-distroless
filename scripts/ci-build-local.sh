#!/usr/bin/env bash
# Single build path for the distroless Gearrium image.
#
# The GitHub workflow and a plain build host run THE SAME code: the workflow
# only supplies the artefact, the tags and the registry credentials.
#
# The GitLab CI job (`.gitlab-ci.yml`) is a quality gate, not a distribution
# path: it calls this script without --push, tags the image under a local name
# and prunes older builds with --keep. Only the GitHub workflow passes --push.
#
# Usage:
#   scripts/ci-build-local.sh --tar release.tar --image ghcr.io/org/repo \
#       --tags "abc123 1.4.2-community latest-community" --edition community \
#       --version 1.4.2 --source-sha <sha256 of the tar> [--smoke] [--push] [--keep N]
#
#   scripts/ci-build-local.sh --src-dir /path/to/compiled-tree --image ghcr.io/org/repo \
#       --tags "ci-dryrun" --version ci-dryrun --smoke
#
#   scripts/ci-build-local.sh --source-image gearrium-community:distroless \
#       --image gearrium-community:ci --tags ci --no-push
#
#   # What the GitLab pipeline does: build, smoke and keep only the newest 2:
#   scripts/ci-build-local.sh --src-dir /path/to/tree --image local/gearrium-distroless \
#       --tags ci --version ci --smoke --keep 2
#
# Input modes (exactly one):
#   --tar <bundle>        vendor release bundle; sha256 is verified first, the
#                         bundle is unpacked, sanitised, and image.tar.gz loaded
#   --src-dir <tree>      compiled release tree (.next + node_modules)
#   --source-image <ref>  an already-loaded release image (conversion only)
#
# Options:
#   --push                push every tag (explicit tool, optional)
#   --no-push             build only (the default)
#   --keep <N>            after a successful build keep the N newest images of
#                         this repository and delete older ones (0/absent = off)
#   --smoke               bring the stand up and check /api/health
#   --smoke-timeout <s>   how long the smoke may wait for health (default 360)
#
# Safety: nothing is pushed unless --push is given; --no-push is the default.
# Exit 0 = built (and pushed if asked), 1 = failure, 2 = usage error.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_DIR=$(pwd)
SCRIPT_DIR="$REPO_DIR/scripts"

TAR=""; SRC=""; SOURCE_IMAGE=""
IMAGE=""; TAGS=""; EDITION="community"; VERSION=""; SHA_SHORT=""; SOURCE_SHA=""
SMOKE=0; PUSH=0; SMOKE_TIMEOUT=360; KEEP=0

usage() { awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tar)          TAR="$2"; shift 2 ;;
    --src-dir)      SRC="$2"; shift 2 ;;
    --source-image) SOURCE_IMAGE="$2"; shift 2 ;;
    --image)        IMAGE="$2"; shift 2 ;;
    --tags)         TAGS="$2"; shift 2 ;;
    --edition)      EDITION="$2"; shift 2 ;;
    --version)      VERSION="$2"; shift 2 ;;
    --sha|--source-sha) SOURCE_SHA="$2"; shift 2 ;;
    --smoke)        SMOKE=1; shift ;;
    --smoke-timeout) SMOKE_TIMEOUT="$2"; shift 2 ;;
    --push)         PUSH=1; shift ;;
    --no-push)      PUSH=0; shift ;;
    --keep)         KEEP="${2:-0}"; shift 2 ;;
    -h|--help)      usage; exit 0 ;;
    *) echo "ci-build-local: unknown flag $1" >&2; exit 2 ;;
  esac
done

die() { echo "✗ $*" >&2; exit 1; }
usage_die() { echo "✗ $*" >&2; exit 2; }
step() { echo; echo "▸ $*"; }

MODES=0
[[ -n "$TAR" ]] && MODES=$((MODES + 1))
[[ -n "$SRC" ]] && MODES=$((MODES + 1))
[[ -n "$SOURCE_IMAGE" ]] && MODES=$((MODES + 1))
[[ "$MODES" -eq 1 ]] || usage_die "pass exactly one of --tar, --src-dir, --source-image (see --help)"
[[ -n "$IMAGE" ]] || usage_die "--image is required"
[[ -n "$TAGS" ]] || usage_die "--tags is required (space separated)"
case "$EDITION" in community|standard) ;; *) usage_die "edition must be community or standard" ;; esac
[[ "$KEEP" =~ ^[0-9]+$ ]] || usage_die "--keep takes a non-negative integer, got '$KEEP'"

# Docker is a runtime dependency, not an argument error: check it only once the
# invocation itself makes sense.
command -v docker >/dev/null || die "docker is not installed"

WORK=""
cleanup() {
  if [[ -n "$WORK" && -d "$WORK" ]]; then rm -rf "$WORK"; fi
}
trap cleanup EXIT

# ── 1. Input ───────────────────────────────────────────────────────────────
if [[ -n "$TAR" ]]; then
  [[ -f "$TAR" ]] || die "no such bundle: $TAR"
  step "verifying the bundle"
  if [[ -n "$SOURCE_SHA" ]]; then
    printf '%s  %s\n' "$SOURCE_SHA" "$TAR" | sha256sum -c - \
      || die "sha256 mismatch for $TAR"
    echo "  sha256 ok: $SOURCE_SHA"
  else
    echo "  note: no --source-sha given; recording the digest instead"
    SOURCE_SHA=$(sha256sum "$TAR" | awk '{print $1}')
  fi

  step "unpacking the bundle"
  WORK=$(mktemp -d)
  tar -xf "$TAR" -C "$WORK"
  # Owner rule: artefacts are cleaned before the build.
  bash "$SCRIPT_DIR/sanitize-artifact.sh" "$WORK" || die "artefact rejected by the sanitiser"
  SOURCE_IMAGE=$(find "$WORK" -maxdepth 3 -name image.tar.gz | head -n1)
  [[ -n "$SOURCE_IMAGE" ]] || die "image.tar.gz not found inside the bundle"
  step "loading the vendor image"
  LOADED=$(docker load -i "$SOURCE_IMAGE" | sed -n 's/^Loaded image: //p' | tail -n1)
  [[ -n "$LOADED" ]] || die "image.tar.gz did not load an image"
  SOURCE_IMAGE="$LOADED"
  echo "  loaded: $LOADED"
fi

MODE="image"
[[ -n "$SRC" ]] && MODE="tree"

# ── 2. Build ───────────────────────────────────────────────────────────────
step "building $IMAGE from $MODE ($([[ $MODE == image ]] && echo "$SOURCE_IMAGE" || echo "$SRC"))"
BUILD_ARGS=()
if [[ "$MODE" == "image" ]]; then
  # The collector stage runs a shell script, so the source must be the vendor
  # release image (slim Debian). Feeding an already-distroless image here fails
  # deep inside the build with 'exec: "/bin/sh": no such file or directory';
  # say so up front instead.
  docker run --rm --entrypoint /bin/sh "$SOURCE_IMAGE" -c true >/dev/null 2>&1 \
    || die "$SOURCE_IMAGE has no /bin/sh: pass the vendor release image (not a distroless one), or use --src-dir/--tar"
  docker build -f Dockerfile.image --build-arg SOURCE_IMAGE="$SOURCE_IMAGE" -t "$IMAGE" .
else
  [[ -d "$SRC/.next" && -d "$SRC/node_modules" ]] \
    || die "$SRC is not a compiled tree (.next + node_modules required)"
  bash "$SCRIPT_DIR/sanitize-artifact.sh" "$SRC" || die "tree rejected by the sanitiser"
  # --provenance/--sbom off: BuildKit attaches attestation manifests, and older
  # registries (including the local one) reject the index with
  # "failed commit on ref ... unexpected status". Provenance is not worth a
  # broken push; the build log and the sha256 of the input artefact are the
  # provenance record here.
  docker buildx build -f Dockerfile.tree \
    --build-context "app=$SRC" --build-context "tools=$REPO_DIR/docker" \
    --provenance=false --sbom=false \
    -t "$IMAGE" --load .
fi

# ── 3. Tags (same list for the workflow and for a dry run) ─────────────────
step "tagging"
for t in $TAGS; do
  docker tag "$IMAGE" "${IMAGE%%:*}:$t"
  echo "  $IMAGE → ${IMAGE%%:*}:$t"
done
# Every tag must resolve before the invariants run (a failed tag is otherwise
# only discovered at push time).
for t in $TAGS; do
  docker image inspect "${IMAGE%%:*}:$t" >/dev/null 2>&1 || die "tag $t did not materialise"
done

# ── 4. Image-level invariants (cheap, run before the stack smoke) ──────────
step "image invariants"
if docker run --rm --entrypoint /bin/sh "$IMAGE" -c true >/dev/null 2>&1; then
  die "the image has a shell — the distroless conversion failed"
fi
echo "  ok: no /bin/sh in the image"
UID_LINE=$(docker run --rm --entrypoint /nodejs/bin/node "$IMAGE" \
             -e 'process.stdout.write(String(process.getuid()))' 2>/dev/null || true)
if [[ "$UID_LINE" == "65532" ]]; then
  echo "  ok: runs as uid 65532"
else
  die "expected uid 65532, got '${UID_LINE:-<none>}'"
fi
# The cleaned stage strips source maps, .env files, VCS data and application
# sources; a scan of the unpacked bundle cannot see inside the built layers, so
# walk the image itself. Any hit fails the build rather than shipping sources.
INVARIANT_OUT=$(docker run --rm --entrypoint /nodejs/bin/node "$IMAGE" \
                  /app/docker/image-invariant.mjs 2>&1) \
  || die "image-level invariant failed:${INVARIANT_OUT:+$'\n'}${INVARIANT_OUT:-<no output>}"
printf '%s\n' "$INVARIANT_OUT" | sed 's/^/  /'

# ── 5. Optional stack smoke (db → valkey → migrate → app) ──────────────────
if [[ "$SMOKE" -eq 1 ]]; then
  step "stack smoke: bringing the stand up with $IMAGE"
  POSTGRES_PASSWORD=$(openssl rand -hex 16 2>/dev/null || echo smoketest)
  AUTH_SECRET=$(openssl rand -hex 32 2>/dev/null || echo smokesecret)
  CONNECTOR_KEY=$(openssl rand -base64 32 2>/dev/null || echo smokekey)
  export POSTGRES_PASSWORD AUTH_SECRET CONNECTOR_ENCRYPTION_KEY="$CONNECTOR_KEY"
  export GEARRIUM_IMAGE="$IMAGE" APP_PORT="${APP_PORT:-39123}" APP_BIND=127.0.0.1
  COMPOSE=(docker compose -p "ci-smoke-$$" -f docker-compose.distroless.yml)
  smoke_down() { "${COMPOSE[@]}" down -v >/dev/null 2>&1 || true; }
  trap 'smoke_down; cleanup' EXIT
  "${COMPOSE[@]}" up -d >/dev/null
  ok=0
  for _ in $(seq 1 $((SMOKE_TIMEOUT / 3))); do
    if curl -fsS "http://127.0.0.1:${APP_PORT}/api/health" >/dev/null 2>&1; then ok=1; break; fi
    sleep 3
  done
  [[ "$ok" -eq 1 ]] || { "${COMPOSE[@]}" logs --tail 40 app >&2 || true; die "app did not answer /api/health within ${SMOKE_TIMEOUT}s"; }
  echo "  ok: /api/health answers"
  CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
          "http://127.0.0.1:${APP_PORT}/api/projects/1/builder-token")
  if [[ "$EDITION" == "community" ]]; then
    [[ "$CODE" == "404" ]] || die "community must answer 404 on builder-token, got $CODE"
    echo "  ok: builder-token → 404 (community)"
  else
    echo "  note: builder-token → $CODE (edition $EDITION)"
  fi
  smoke_down
  trap cleanup EXIT
fi

# ── 6. Push (never implicit) ───────────────────────────────────────────────
if [[ "$PUSH" -eq 1 ]]; then
  step "pushing"
  for t in $TAGS; do
    docker push "${IMAGE%%:*}:$t"
  done
else
  step "not pushing (--push absent); local tags:"
  for t in $TAGS; do echo "  ${IMAGE%%:*}:$t"; done
  # The image ID is what a report or an operator needs to find the artefact
  # again on this host: the tag can be reused by the next run, the ID cannot.
  first_tag=$(printf '%s\n' $TAGS | head -n1)
  IMAGE_ID=$(docker images --format '{{.ID}}' "${IMAGE%%:*}:$first_tag" 2>/dev/null | head -n1 || true)
  echo "  image id: ${IMAGE_ID:-<unknown>} (${IMAGE%%:*}:$first_tag)"
fi

# ── 7. Retention (opt-in, local builds only) ────────────────────────────────
# A runner that builds on every push accumulates images until the disk fills.
# --keep N keeps the N newest images of this repository and removes the older
# ones. The image just built is never a candidate, even if its CreationTime
# ties with another tag (docker resolves ties by tag order, not by recency).
if [[ "$KEEP" -gt 0 ]]; then
  step "retention: keeping the $KEEP newest ${IMAGE%%:*} image(s)"
  current_id=$(docker images --format '{{.ID}}' "${IMAGE%%:*}:$(printf '%s\n' $TAGS | head -n1)" 2>/dev/null | head -n1 || true)
  # One line per repository:tag, newest first. Filter by the exact repository
  # name so other projects on the same host are never touched.
  mapfile -t REPO_LINES < <(docker images --format '{{.ID}}|{{.Repository}}:{{.Tag}}|{{.CreatedAt}}' \
    | awk -F'|' -v repo="${IMAGE%%:*}" '$2 ~ ("^" repo ":")' \
    | sort -t'|' -k3,3r)
  # bash < 4.4 treats an empty array expansion as unbound under `set -u`.
  if [[ "${#REPO_LINES[@]}" -eq 0 ]]; then
    echo "  nothing to trim (no image matched ${IMAGE%%:*})"
  fi
  kept=0; removed=0
  declare -A SEEN=()
  # A ref that this run just wrote is never a removal candidate, whatever the
  # ID comparison says: losing the tag would make the build unreferenceable.
  declare -A CUR=()
  for t in $TAGS; do CUR["${IMAGE%%:*}:$t"]=1; done
  for line in ${REPO_LINES[@]+"${REPO_LINES[@]}"}; do
    id="${line%%|*}"; rest="${line#*|}"; ref="${rest%%|*}"
    # Count distinct images, not tags: several tags of one build are one image.
    if [[ -n "${SEEN[$id]:-}" ]]; then
      if [[ -z "${CUR[$ref]:-}" && "$id" != "$current_id" && "$kept" -ge "$KEEP" ]]; then
        docker rmi "$ref" >/dev/null 2>&1 && { echo "  removed tag $ref (image $id)"; removed=$((removed + 1)); }
      fi
      continue
    fi
    SEEN[$id]=1
    if [[ "$id" == "$current_id" || -n "${CUR[$ref]:-}" ]]; then
      echo "  keep   $ref (image $id) — just built"
      kept=$((kept + 1))
      continue
    fi
    if [[ "$kept" -lt "$KEEP" ]]; then
      echo "  keep   $ref (image $id)"
      kept=$((kept + 1))
    else
      if docker rmi "$ref" >/dev/null 2>&1; then
        echo "  removed $ref (image $id)"
        removed=$((removed + 1))
      else
        echo "  skip   $ref (image $id) — in use by a running container"
      fi
    fi
  done
  echo "  kept $kept image(s), removed $removed tag(s)"
fi

echo
echo "✓ done: $IMAGE ($EDITION $VERSION) [mode=$MODE]"
exit 0