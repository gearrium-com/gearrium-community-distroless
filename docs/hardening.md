# Hardening and the anti-hosting rules

The Community edition exists so engineers can run Gearrium **for their own
organisation**. Nothing in this stand should make it easy to resell hosting.
Three layers, from compiled-in to operator-side.

## Layer 1 — already enforced by the Community build (compiled, not configurable)

> These controls live in the application binary, not in this repository: this
> packaging repo cannot verify them by itself, and the validation runs used a
> standard tree, where none of them should hold. Treat the table as the
> vendor's design statement and the checklist below as what to confirm on the
> first Community image.

| Control | Mechanism |
|---|---|
| No platform billing | subscription/Stripe paths stop at the billing-secret chokepoint; System → Billing and the Config Billing tab return 404 or are hidden |
| No vendor Builder | no Open Builder UI, no Builder keys panel; Builder tokens are never signed or accepted |
| One fixed plan | `COMMUNITY_PLAN` is defined in code — editing `subscription_plans` in the database lifts nothing |
| 10 editing seats per billing account | enforced by the same seat checks every plan uses; viewers and portal users are not seats |
| Registration by invitation only | on by default; the register form and first Google/Apple sign-in for unknown emails are refused (an admin may open it — don't, see below) |

Verify after install (from the host). The probe is an unauthenticated POST:

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X POST \
  "http://127.0.0.1:${APP_PORT:-3000}/api/projects/1/builder-token"
# 404 = Community (the endpoint is not compiled in)
# 401 = standard edition (the endpoint exists and demands auth) — wrong artefact
```

The `401` branch is the one that was observed in validation: the only artefact
available was a standard compiled tree. Communities must answer `404`; that
side of the check is built into the CI smoke gate but has not yet been run
against a real Community bundle, so do not accept a stand on the probe alone
before the Community image exists (P1).

## Layer 2 — operator measures on this stand

These are yours; none of them are in the Dockerfile on purpose.

1. **Keep the app on loopback.** `APP_BIND=127.0.0.1` (the compose default).
   If you need TLS, enable the bundled Caddy profile (`DOMAIN=…`,
   `COMPOSE_PROFILES=tls`) and let only 80/443 face out. PostgreSQL and Valkey
   stay unpublished on the internal network.
2. **Leave invitation-only sign-up switched on.** Onboarding strangers is step
   zero of becoming somebody's host: one bootstrapped admin, invited members,
   done.
3. **One `CONNECTOR_ENCRYPTION_KEY` per stand, backed up separately from
   database dumps.** Integration credentials are then physically non-portable;
   the stand cannot become shared secret storage for other operators.
4. **Keep the MCP/API surface minimal.** `/api/mcp` and API tokens carry your
   data and act as you: never publish `/api/mcp` beyond loopback (or your TLS
   proxy), never issue long-lived tokens "just in case", scope them per tool
   group.
5. **Do not add replicas.** This compose is one app instance on purpose.
   Multi-node modes assume shared secrets, shared object storage and sticky
   routing; running them from a community stand creates the false impression of
   infrastructure that is not there (and the licensing questions that come
   with hosting).
6. **Local storage only.** Uploads live in the `uploads` volume. S3-compatible
   backends are optional; for a community stand, keep them off — no external
   bucket piling up third-party tenants' files.
7. **Backups are yours.** `pg_dump` + the `uploads` volume on a schedule,
   stored off-box. Managed/vendor backup services are not part of Community.
8. **Integrations point at YOUR accounts only.** SMTP, AI providers, messengers,
   payment PSPs in product flows — every one of them must be configured with
   your own credentials, never shared ones, and stay unset if you do not use
   them.

## Layer 3 — notes for downstream distributors

- Re-release only images built with `EDITION=community`; the smoke probe above
  is the acceptance test (`404`) — but it has not been demonstrated on a real
  Community bundle yet, so require the CI run to print
  `ok: builder-token → 404 (community)` rather than trusting the build to have
  been configured for the right edition.
- Do not rebrand to hide the seat/plan caps; they are the license.
- Pin the distroless base and the Node major together when bumping (see
  Dockerfile.image: `nodejs24-debian12` ↔ `node:24` artifacts).

## Base image pinning

Both bases are pinned by **tag + index digest**, not by tag alone: a floating
`nodejs24-debian12` silently changes the runtime (and its glibc) between builds,
which is exactly the drift the collector's glibc guard refuses.

| Base | Pinned reference |
|---|---|
| distroless runtime | `gcr.io/distroless/nodejs24-debian12:nonroot@sha256:14d42e2511532589a7c7e01a753667a74fcc96266e137e8125006b87b0c32d0a` (index; amd64 manifest `sha256:6c75c6e4…`) |
| tree build base | `node:24.9.0-slim@sha256:3e69116c924bfcba6c6979aff60d966c37aef56d488ce091c69d442ebec9f103` (index) |

To bump:

1. `docker buildx imagetools inspect gcr.io/distroless/nodejs24-debian12:nonroot`
   and take the **index** digest (not the amd64 manifest);
2. resolve the matching `node:<version>-slim` digest the same way — the two must
   stay on the same Debian release, or the collector's glibc guard stops the
   build (by design);
3. update both `ARG` lines, run `bash tests/run-all.sh`, then rebuild and re-run
   the stack smoke.

The base already carries tzdata, ca-certificates, libssl, libstdc++ and
libgcc_s; do not copy those in — the filter excludes them on purpose.

## Licensing

The Community edition is free to run for your own organisation under the
vendor's Community terms; it is not a right to resell hosted access.

The **packaging** in this repository is distributed under the
[Gearrium Terms of Use](https://doc.gearrium.com/terms-of-use) — the notice is
`public/LICENSE` in this tree and `LICENSE` in the published export. The
**image content** is a separate work and remains under the vendor release
terms; this repository changes packaging, not terms, and grants no trademark
or resale rights.
