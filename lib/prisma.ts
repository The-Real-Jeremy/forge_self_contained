/**
 * Prisma client — airgapped / SQLite build.
 *
 * The upstream module opens a pg.Pool against Lakebase with OAuth credential
 * rotation and pooler failover. In the airgapped build we just open a single
 * PrismaClient against a local SQLite file (DATABASE_URL=file:/tmp/forge.db)
 * using the better-sqlite3 driver adapter.
 *
 * Keeps the same exported surface as the upstream so consumers compile:
 *   - getPrisma(): Promise<PrismaClient>
 *   - withPrisma<T>(fn): Promise<T>
 *   - isDatabaseReady(): boolean
 *   - invalidatePrismaClient(): Promise<void>
 *   - getDatabaseAuthRuntimeState(): { ... }
 */

import Database from "better-sqlite3";
import { PrismaBetterSqlite3 } from "@prisma/adapter-better-sqlite3";
import { PrismaClient } from "@/lib/generated/prisma/client";
import { createScopedLogger } from "@/lib/logger";

const log = createScopedLogger({ origin: "Prisma", module: "sqlite" });

const globalForPrisma = globalThis as unknown as {
  __prisma: PrismaClient | undefined;
  __dbReady: boolean | undefined;
  __dbPath: string | undefined;
  __initInFlight: Promise<PrismaClient> | null | undefined;
};

globalForPrisma.__dbReady ??= false;
globalForPrisma.__initInFlight ??= null;

function resolveDbPath(): string {
  const url = process.env.DATABASE_URL;
  if (url?.startsWith("file:")) {
    return url.slice("file:".length);
  }
  return process.env.FORGE_DB_PATH || "/tmp/forge.db";
}

async function buildClient(): Promise<PrismaClient> {
  const dbPath = resolveDbPath();
  globalForPrisma.__dbPath = dbPath;

  const db = new Database(dbPath);
  db.pragma("journal_mode = WAL");
  db.pragma("foreign_keys = ON");

  const adapter = new PrismaBetterSqlite3({ url: `file:${dbPath}` });
  const prisma = new PrismaClient({ adapter });

  globalForPrisma.__prisma = prisma;
  globalForPrisma.__dbReady = true;

  log.info("SQLite client created", { dbPath });
  return prisma;
}

export async function getPrisma(): Promise<PrismaClient> {
  if (globalForPrisma.__prisma) return globalForPrisma.__prisma;
  if (globalForPrisma.__initInFlight) return globalForPrisma.__initInFlight;

  globalForPrisma.__initInFlight = buildClient().finally(() => {
    globalForPrisma.__initInFlight = null;
  });
  return globalForPrisma.__initInFlight;
}

export function isDatabaseReady(): boolean {
  return globalForPrisma.__dbReady ?? false;
}

export async function invalidatePrismaClient(): Promise<void> {
  const old = globalForPrisma.__prisma;
  globalForPrisma.__prisma = undefined;
  globalForPrisma.__dbReady = false;
  if (old) {
    try {
      await old.$disconnect();
    } catch {
      // best-effort
    }
  }
}

/**
 * Execute a callback with a PrismaClient. Airgapped SQLite has no credential
 * rotation or auth-error surface to retry against, so this is a thin wrapper.
 */
export async function withPrisma<T>(fn: (prisma: PrismaClient) => Promise<T>): Promise<T> {
  const prisma = await getPrisma();
  return fn(prisma);
}

/**
 * Runtime state — kept for compatibility with the upstream health endpoint.
 * All Lakebase-specific fields are reported as stubs.
 */
export function getDatabaseAuthRuntimeState(): {
  ready: boolean;
  authMode: "oauth" | "native_password";
  poolerFailoverCount: number;
  poolerConsecutiveSuccesses: number;
  lastSelectedEndpointKind: "pooler" | "direct" | null;
  requirePooler: boolean;
  runtimeMode: string;
  enablePoolerExperiment: boolean;
  poolerAttemptEnabled: boolean;
  poolerReadinessSuccessTarget: number;
  poolerReadinessGatePassed: boolean;
} {
  return {
    ready: isDatabaseReady(),
    authMode: "oauth",
    poolerFailoverCount: 0,
    poolerConsecutiveSuccesses: 0,
    lastSelectedEndpointKind: null,
    requirePooler: false,
    runtimeMode: "airgapped_sqlite",
    enablePoolerExperiment: false,
    poolerAttemptEnabled: false,
    poolerReadinessSuccessTarget: 0,
    poolerReadinessGatePassed: true,
  };
}
