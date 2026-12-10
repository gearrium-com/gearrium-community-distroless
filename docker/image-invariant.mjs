// Image-level invariant for the distroless runtime: the image must carry no
// application source, no source maps, no .env files and no VCS data.
//
// Runs inside the built image (no shell there, so it is plain Node):
//   docker run --rm --entrypoint /nodejs/bin/node <image> /app/docker/image-invariant.mjs
//
// The cleaned build stage strips these; this walker proves the built layers
// really are clean, which a scan of the unpacked bundle cannot do.
import { readdirSync } from "node:fs";
import { join, relative } from "node:path";

const ROOT = process.env.INVARIANT_ROOT || "/app";
// Compiled output and third-party packages legitimately contain .ts/.tsx/.jsx
// (type declarations, fixtures); they are not application source.
const ALLOW_PREFIXES = ["node_modules", ".next", "packages"];
// A top-level `next.config.ts` is load-bearing: `next start` loads it through a
// TypeScript loader. Config files are not application source either.
const CONFIG_RE = /^[^/]+\.config\.(ts|mts|cts)$/;
const SRC_SUFFIXES = [".ts", ".tsx", ".jsx"];

const violations = [];

function walk(dir) {
  let entries;
  try {
    entries = readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const ent of entries) {
    const full = join(dir, ent.name);
    const rel = relative(ROOT, full);
    if (ent.isSymbolicLink()) continue;
    if (ent.isDirectory()) {
      if (ent.name === ".git" || ent.name === ".hg" || ent.name === ".svn") {
        violations.push(`${rel}/ (VCS directory)`);
        continue;
      }
      walk(full);
      continue;
    }
    if (!ent.isFile()) continue;
    if (ent.name.endsWith(".map")) {
      violations.push(`${rel} (source map)`);
      continue;
    }
    if (ent.name === ".env" || ent.name.startsWith(".env.")) {
      violations.push(`${rel} (environment file)`);
      continue;
    }
    if (SRC_SUFFIXES.some((s) => ent.name.endsWith(s))) {
      // Type declaration files are not application source (next-env.d.ts, …).
      if (ent.name.endsWith(".d.ts")) continue;
      if (ALLOW_PREFIXES.some((p) => rel === p || rel.startsWith(`${p}/`))) continue;
      if (CONFIG_RE.test(rel)) continue;
      violations.push(`${rel} (application source)`);
    }
  }
}

walk(ROOT);

if (violations.length > 0) {
  console.error(`✗ ${violations.length} forbidden file(s) under ${ROOT}:`);
  for (const v of violations.slice(0, 40)) console.error(`    ${v}`);
  if (violations.length > 40) console.error(`    … ${violations.length - 40} more`);
  process.exit(1);
}
console.log(`✓ ${ROOT}: no source maps, .env files, VCS data or application sources`);