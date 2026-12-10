// Docker HEALTHCHECK for the distroless runtime image.
// The distroless base has no curl and no shell, so the probe is plain Node.
// Any HTTP response from /api/health counts as "the server is up"; the
// endpoint itself reports db/valkey status in its body for the operator.
const port = process.env.PORT || 3000;
const url = `http://127.0.0.1:${port}/api/health`;
try {
  const res = await fetch(url, { signal: AbortSignal.timeout(4000) });
  process.exit(res.ok ? 0 : 1);
} catch {
  process.exit(1);
}
