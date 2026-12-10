// Applies the SQL migrations in ./drizzle to DATABASE_URL.
//
// Why not `drizzle-kit migrate`: drizzle-kit is a devDependency and the image
// is pruned to production deps. The runtime migrator in drizzle-orm applies the
// same journal with the same tracker table, so a database migrated here is
// indistinguishable from one migrated by `bun run db:migrate`.
//
// Extensions first: migration 0000 needs `vector` and `pg_trgm`. It creates
// them itself, but doing it here turns a missing privilege into a clear message
// instead of a failure inside the migration. That needs a role that may CREATE
// EXTENSION — the bundled Postgres user is a superuser; a managed database must
// have them enabled up front.
//
// A Postgres advisory lock serialises concurrent starts, so two containers
// booting together cannot interleave DDL.
import postgres from 'postgres';
import { drizzle } from 'drizzle-orm/postgres-js';
import { migrate } from 'drizzle-orm/postgres-js/migrator';

const url = process.env.DATABASE_URL;
if (!url) {
  console.error('[migrate] DATABASE_URL is not set');
  process.exit(1);
}

const LOCK_KEY = 7_424_001; // arbitrary, app-wide constant
const sql = postgres(url, { max: 1, onnotice: () => {} });

async function waitForDatabase() {
  const deadline = Date.now() + 60_000;
  for (let attempt = 1; ; attempt++) {
    try {
      await sql`select 1`;
      return;
    } catch (err) {
      if (Date.now() > deadline) throw err;
      console.log(`[migrate] database not ready (attempt ${attempt}): ${err.code ?? err.message}`);
      await new Promise((r) => setTimeout(r, 2000));
    }
  }
}

try {
  await waitForDatabase();
  await sql`select pg_advisory_lock(${LOCK_KEY})`;
  for (const ext of ['vector', 'pg_trgm']) {
    try {
      await sql.unsafe(`CREATE EXTENSION IF NOT EXISTS ${ext}`);
    } catch (err) {
      throw new Error(
        `cannot enable Postgres extension "${ext}": ${err.message}. ` +
          'Use the bundled pgvector image, or enable it on your database first.',
      );
    }
  }
  console.log('[migrate] applying migrations');
  await migrate(drizzle(sql), { migrationsFolder: './drizzle' });
  console.log('[migrate] up to date');
  await sql`select pg_advisory_unlock(${LOCK_KEY})`;
  await sql.end();
} catch (err) {
  console.error('[migrate] FAILED:', err.message ?? err);
  await sql.end({ timeout: 2 }).catch(() => {});
  process.exit(1);
}
