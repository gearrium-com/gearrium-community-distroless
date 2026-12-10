# Gearrium Community — Distroless Docker stand

Minimal, hardened single-node deployment of **Gearrium Community** — the free,
self-hosted edition of the Gearrium platform (data tables, documents, portals,
automations, MCP API) — packaged on a
[Distroless](https://github.com/GoogleContainerTools/distroless) runtime:
no shell, no package manager, no application source inside the container.

This repository contains **deployment material only**: Dockerfiles, a compose
file, an installer and documentation. It ships no application source code and
must never be asked to.

| | |
| --- | --- |
| Edition | Community (free, compiled into the image: 10 editing seats per account, invitation-only sign-up, no platform billing, no vendor Builder) |
| Topology | one node: app + PostgreSQL 17 (pgvector) + Valkey 8, optional Caddy TLS |
| Runtime | `gcr.io/distroless/nodejs24-debian12:nonroot`, UID 65532, `cap_drop: ALL` |
| Input artifact | the vendor Community release bundle (`codedocs-community-<sha>.tar`) **or** a compiled release tree |

## Prerequisites

Linux host with Docker (with the `compose` plugin; `buildx` for tree mode).
Budget ≥ 4 GB RAM for the app (vendor sizing, not measured here) and ~25 GB
free disk for a tree build: the measured run used an 8.1 GB build context and
produced a 4.2 GB image starting from 18 GB free, but `--load` alone wants
~10 GB — prune the buildx cache (`docker buildx prune -af`) before a rebuild
instead of trusting the free-space estimate.

## Validation status

What was actually executed, and what is still a release-side promise:

| Check | Where | Evidence |
| --- | --- | --- |
| tree mode: build + stand | a Linux Docker host | health 200 with `db`/`valkey` ok; no `/bin/sh`; uid 65532; sharp renders PNG/JPEG; migrate exits 0 (`drizzle.__drizzle_migrations`, 260 rows); `builder-token` → **401** (standard edition) |
| static checks T-01…T-05, T-09…T-19 | a Linux Docker host | `bash tests/run-all.sh` exit 0, mutation controls flip the owning suite |
| CI path: `scripts/ci-build-local.sh --src-dir` (the same script the workflow calls) | a Linux Docker host | image built, invariants ok, smoke stand healthy, `docker push` never invoked (`--no-push`) |
| image mode (`--tar`), Community `404`, GHCR publish | — | **not yet run**: needs the vendor Community bundle (P1) and org registry permission (P3, owner) |

The default host port is 3000; when it is taken, pass `--port` to the installer
(the validation run used a spare high port for that reason).

## Quick start — image mode (recommended)

> Not yet exercised end-to-end: no vendor Community bundle was available while
> this repository was validated. The installer is the same code path that tree
> mode uses (validated); the bundle download and `docker load` half is untested.

1. Download the Community release bundle from the vendor's download pointer
   (`latest-community.json`: `version`, `edition`, `file`, `url`, `sha256`)
   and verify it:

   ```bash
   curl -fsS "$RELEASE_URL/latest-community.json" -o latest.json
   curl -fL -C - --retry 5 -o release.tar "$(jq -r .url latest.json)"
   echo "$(jq -r .sha256 latest.json)  release.tar" | sha256sum -c -
   ```

   Never skip the checksum. Never hard-code the version — read the pointer.
   The vendor has not published `latest-community.json` yet, so today the
   bundle has to be supplied by hand; `curl` of the pointer returns 404.

2. Build the distroless image from the bundle and start the stand:

   ```bash
   ./install-distroless.sh --tar release.tar
   ```

   The script loads the vendor image, runs `Dockerfile.image` (pure conversion
   — nothing is recompiled), generates secrets into `.env`, and brings up
   `db → valkey → migrate → app`. It prints the admin password at the end.

## Quick start — tree mode

If you received a compiled release **tree** instead of a Docker image (the
deploy artifact of a self-hosted install: `.next`, `node_modules`,
`worker-dist`, `public`, …):

```bash
./install-distroless.sh --src-dir /path/to/tree
# a spare high port when 3000 is busy:
#   ./install-distroless.sh --src-dir /path/to/tree --port 3400 \
#     --url http://localhost:3400
```

The collector stage reproduces the vendor runtime's library set (Node 24 +
libvips) and strips stray source maps and caches; the final layering is
identical to image mode. This is the mode that was validated end-to-end (see
*Validation status*).

## Verifying it is really Community, and really distroless

The edition probe is one unauthenticated request: a **standard** build answers
`401` (the endpoint exists and wants a session), a **Community** build must
answer `404` because the vendor Builder is not compiled in.

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X POST \
  "http://127.0.0.1:${APP_PORT:-3000}/api/projects/1/builder-token"
# standard  → 401   (observed on the validated standard fallback tree)
# Community → 404   (expected; not yet observed — no Community artefact was
#                    available during validation, see *Validation status*)
```

Distroless invariants — both were checked on the validated image:

```bash
# No shell inside; must fail with "no such file or directory":
docker exec gearrium-community-distroless-app-1 /bin/sh

# Non-root. The distroless base ships no `id` binary, so ask Node instead:
docker run --rm --entrypoint /nodejs/bin/node gearrium-community:distroless \
  -e 'console.log(process.getuid())'      # 65532
```

After signing in as `admin` (password in `.env`), these are the acceptance
checks to walk through — none of them was exercised in the validation runs,
which never opened the UI: **System → Config** has no Billing tab, **Security**
shows *Registration by invitation only* switched on, and a project's invite
dialog reads *Editor seats: …/10 used*.

## Updating

Back up first — an update **cannot be rolled back by downgrading the tag**, because
migrations only run forward:

```bash
pg_dump -U codedocs codedocs > backup-$(date +%F).sql     # inside the db container
# …plus the `uploads` and `traces` volumes (docker run --rm -v <vol>:/v busybox tar czf - /v > <vol>.tgz)
```

### Pull mode (published image)

Pin the version in production; `latest-community` moves with every release.

```bash
# .env
GEARRIUM_VERSION=<version>-community
```

```bash
docker compose -f docker-compose.ghcr.yml pull
docker compose -f docker-compose.ghcr.yml up -d   # migrate runs, then app is replaced
```

The new image's `migrate` service runs before the app is recreated
(`service_completed_successfully`); the app starts only after it exits 0. To roll
back, set `GEARRIUM_VERSION` to the previous tag; that restores the **code** but
not a schema that a newer migration already changed — if the previous version
refuses the migrated schema, restore the backup above instead.

### Bundle mode (rebuild locally)

```bash
# fetch + verify the new bundle as above (always pass --sha256), then:
./install-distroless.sh --tar release-new.tar --sha256 <digest>
```

The installer already runs `docker compose up -d`; migrations run in the
one-shot `migrate` service before the new app starts, and the app restarts only
after `migrate` exits 0. Re-running the installer never rotates existing
secrets in `.env`.

### Graceful stop

The app service carries `stop_grace_period: 45s`. Docker's 10 s default sends
SIGKILL in the middle of an import or upload, which leaves queue rows in
`running` and half-written files behind; 45 s lets in-flight work finish. The
validation run confirmed `docker compose stop app` exits on its own well inside
that window.

## How the distroless adaptation works

The standard vendor release image starts through `/bin/sh` `entrypoint.sh`
(migrate → exec) and probes health with `curl` (as described by the vendor
bundle; the bundle itself was not available during validation). A distroless
image has neither shell nor curl, so:

- **migrations** moved to a one-shot `migrate` service (`service_completed_successfully`
  gates the app start) — `docker/migrate.mjs` is this repository's own runner,
  but it uses the `drizzle-orm` runtime migrator against the same journal and
  the same tracker table the vendor's `db:migrate` uses, so the resulting
  database is indistinguishable (validated: 260 rows in
  `drizzle.__drizzle_migrations`);
- **healthcheck** runs `docker/healthcheck.mjs` under the image's Node. It
  treats a non-2xx answer as unhealthy, and `/api/health` itself answers 503
  when the database or Valkey is down (measured: `stop db` → **503** with
  `"status":"degraded"`), so a lost dependency flips the container to
  `unhealthy`. Note that Docker does **not** restart on `unhealthy` —
  `restart: unless-stopped` reacts to exit only. The probe marks the state for
  an operator or an external auto-heal; it does not repair it;
- **PID 1 reaping** via compose `init: true` instead of tini;
- **native libraries** (libvips and the transitive `ldd` closure of every
  `*.node` binary) are collected in a build stage and copied into the final
  root filesystem; glibc itself comes from the distroless base.

## Hardening notes — keep this off the hosting-business path

This stand is for **your own organisation**. Before exposing anything, apply
the vendor-recommended limits (full list: [`docs/hardening.md`](docs/hardening.md)):

- the app port stays on `127.0.0.1`; only Caddy (or your proxy) faces the public;
- registration is invitation-only by default in Community — leave it on;
- do not hand out long-lived MCP/API tokens to untrusted users;
- one `CONNECTOR_ENCRYPTION_KEY` per stand: integrations are not portable by design;
- the Community build already removes platform billing and the vendor Builder;
  they cannot be re-enabled by configuration.

## Pull mode — run the published image

CI builds the image and publishes it to the GitHub organisation registry, so a
server needs no build toolchain at all. **No image has been published yet**
(the push was never exercised), so treat this as the intended path until the
first release is out (release steps: [`docs/RELEASING.md`](docs/RELEASING.md)).

```bash
cp .env.example .env          # fill POSTGRES_PASSWORD, AUTH_SECRET,
                              # CONNECTOR_ENCRYPTION_KEY (+ ADMIN_INITIAL_PASSWORD)
docker compose -f docker-compose.ghcr.yml pull
docker compose -f docker-compose.ghcr.yml up -d
```

`docker-compose.ghcr.yml` is the same stack and the same hardening model as
`docker-compose.distroless.yml`; only the image source differs
(`ghcr.io/gearrium-com/${GEARRIUM_IMAGE_NAME:-gearrium-community-distroless}:${GEARRIUM_VERSION:-latest-community}`).
The community line tags `<version>-community`, `<sha>` and `latest-community` —
never a bare `latest`, which belongs to the standard line in the same registry.
Private packages need `docker login ghcr.io` with a token carrying
`read:packages`.

## CI — two pipelines, two different jobs

There is exactly one build path (`scripts/ci-build-local.sh`) and two callers,
and they are not the same thing:

| Pipeline | What it does | Where the image ends up |
| --- | --- | --- |
| `.github/workflows/build-distroless.yml` | builds from the release artefact, verifies and sanitises it, smokes the stack, **publishes** | GHCR — the public channel |
| `.gitlab-ci.yml` | runs the static suite, then builds and smokes the image as a **quality gate** | nowhere: a local tag on the build host, trimmed to the newest 2 builds (`--keep 2`) |

Distribution has exactly two shapes: the **public channel** is GHCR, filled by
GitHub Actions; the **laboratory/stand** path is a release tarball plus
`install-distroless.sh` on the target host. The internal GitLab pipeline
distributes nothing — it produces no artefact anyone pulls, and no registry is
a push target of this repository. Its only products are a pass/fail signal and
a smoke-tested image that stays on the runner until retention removes it.

### GitHub Actions — the publishing pipeline

The workflow builds from a **release artefact**, never from sources, and calls
`scripts/ci-build-local.sh`, so a local run and a CI run execute the same code.

The workflow builds from a **release artefact**, never from sources, and calls
`scripts/ci-build-local.sh`, so a local run and a CI run execute the same code.

- Triggers: `push` to `main` (builds only when the repository variables
  `GEARRIUM_ARTIFACT_URL` / `GEARRIUM_ARTIFACT_SHA256` / `GEARRIUM_VERSION` are
  set), `workflow_dispatch` (`artifact_url`, `artifact_sha256`, `version`,
  `edition` ∈ community/standard — all optional, they fall back to those
  variables, and the run aborts unless a URL, a sha256 and a version resolve),
  and `release: published`, where the bundle and its `.sha256` sidecar are read
  from the release assets.
- Order: download → verify sha256 → **sanitise** the unpacked artefact →
  `docker build` via `Dockerfile.image` → image invariants → optional stack
  smoke (`/api/health`; `builder-token` must be 404 for community and is only
  reported as a note for standard) → push.
- Auth: job-scoped `GITHUB_TOKEN` (`contents: read`, `packages: write`). No PAT
  is stored in the repo. Pushing needs org registry permission — that is the
  owner step, not something the workflow can grant itself.
- Concurrency is grouped per edition with `cancel-in-progress: false`, so two
  releases cannot race the moving `latest-*` tag.
- Not yet executed: no workflow run has happened (the repository has no GitHub
  remote yet). The build half was validated locally on the same script with
  `--no-push`; the GHCR push and the release trigger remain owner steps.

Local dry run (no push), same tags, same checks:

```bash
scripts/ci-build-local.sh --tar release.tar --source-sha <sha256> \
  --image ghcr.io/gearrium-com/gearrium-community-distroless \
  --tags "abc123 1.4.2-community latest-community" --version 1.4.2 --smoke
```

Omitting `--push` is the safe default and what was exercised: the tags are
created locally and nothing leaves the host. A tree input works the same way
(`--src-dir /path/to/tree`); `--source-image` accepts only a vendor **slim**
image — a distroless image has no shell for the collector stage.

### GitLab CI — the quality gate

`.gitlab-ci.yml` runs `bash tests/run-all.sh`, then builds the image from
`RELEASE_TAR` or `ARTIFACT_TREE` and smoke-tests it. It deliberately has no
`before_script`, no `docker login` and no `--push`: there is no push, so there
is nothing to authenticate or preflight. The image is tagged
`local/gearrium-distroless` and `--keep 2` deletes older builds on that host,
because a runner that keeps every image eventually has no disk. A green
pipeline means "the packaging and the image are good", not "a release is out".

### Artefact sanitiser (`scripts/sanitize-artifact.sh`)

Vendor bundles (and compiled trees) are produced on build machines and drag
along things that must not reach a published image. The sanitiser runs before
every build (CI and local) and **fails the build** rather than shipping them:

- removes `.git`/`.hg`/`.svn`, editor state, `.env*` (except `.env.example`),
  backups, key material, build caches (`.next/cache`, `node_modules/.cache`,
  `.turbo`), build logs, core dumps and non-runtime dev dependencies
  (`--keep-dev-deps` opts out);
- keeps the runtime untouched (`.next`, `node_modules`, `worker-dist`,
  `public`, `docker/*.mjs`); source maps are reported here and removed later in
  the build: both Dockerfiles delete every `*.map` (tree mode in the collector,
  image mode in the `cleaned` stage) and the built image is then walked by
  `docker/image-invariant.mjs`, which fails the build on any leftover;
- keeps `node_modules/typescript` when the tree carries a `*.config.ts` —
  `next start` loads it through a TypeScript loader and would otherwise try to
  `npm install` at boot, offline, inside a shell-free container;
- refuses the artefact (exit 1) if an authored `src/` tree or `.ts/.tsx/.jsx`
  sources remain outside `node_modules`/`.next`/`packages`, or if a
token/private-key-shaped string is found in authored files. The secret scan
  deliberately skips `node_modules` and `.next`: third-party fixtures and
  docs there contain key-shaped examples (they rejected a genuine vendor tree
  once) and are not content this repository authors.

## Repository layout

```
Dockerfile.image                  conversion of a released vendor image → distroless
Dockerfile.tree                   compiled release tree → distroless (no vendor image)
docker-compose.distroless.yml     one-node stand: db, valkey, migrate, app, optional caddy
install-distroless.sh             verify (with --sha256), build, generate secrets, start, wait for health
docker/healthcheck.mjs            /api/health probe for the shell-free runtime
docker/migrate.mjs                drizzle runtime migrator used by the one-shot service
.env.example                      the settings the stand needs, with defaults
docs/hardening.md                 anti-hosting recommendations, checklists
docker-compose.ghcr.yml           pull mode: the same stand on a published image
scripts/ci-build-local.sh         single build+tag+smoke path (CI and local)
scripts/export-public.sh          export the public tree as one orphan commit
docker/image-invariant.mjs        walk the built image: no maps, .env, VCS or sources
scripts/sanitize-artifact.sh      clean and reject a release artefact before building
.github/workflows/build-distroless.yml  build the artefact, push to GHCR
```

## Support

Issues and pull requests in this repository. The Community edition receives
release bundles from the vendor's Community release line
(`codedocs-community-*`); this repository turns any such bundle into a
distroless deployment without touching application source.

## License

The **packaging** in this repository (Dockerfiles, compose files, scripts,
tests and documentation) is distributed under the
[Gearrium Terms of Use](https://doc.gearrium.com/terms-of-use). The
**application** inside any image built from a vendor release artefact is a
separate work under the vendor's own licence: nothing here grants, extends or
replaces those terms, and nothing here grants a right to resell hosted access.
See [`LICENSE`](LICENSE) for the full notice and
[`docs/hardening.md`](docs/hardening.md) §Licensing for what the Community
edition does and does not permit.

In this source tree the notice lives in `public/LICENSE`; the published copy
places it at `LICENSE` (see [`PUBLISHING.md`](PUBLISHING.md) §2).
