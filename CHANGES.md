# Changes vs upstream Databricks Forge

This repo is a fork of [althrussell/databricks-forge](https://github.com/althrussell/databricks-forge) adapted to run in an airgapped Databricks workspace with only a SQL warehouse and a single chat serving endpoint.

## Modified files

### Persistence layer (Lakebase → SQLite)

- **`prisma/schema.prisma`** — datasource provider swapped from `postgresql` to `sqlite`; `ForgeEmbedding` model removed (it used `Unsupported("vector(1024)")` which has no SQLite equivalent).
- **`lib/prisma.ts`** — rewritten: opens a single `PrismaClient` backed by `@prisma/adapter-better-sqlite3` against a local SQLite file (`DATABASE_URL=file:/tmp/forge.db`). Exports match the upstream surface (`getPrisma`, `withPrisma`, `isDatabaseReady`, `invalidatePrismaClient`, `getDatabaseAuthRuntimeState`) so call sites compile unchanged.
- **`lib/lakebase/provision.ts`** — replaced with stubs. Every export preserves its original signature but does nothing — `canAutoProvision()` returns `false`, connection-URL helpers throw, credential helpers return null/0.
- **`lib/lakebase/reset.ts`** — pgvector `TRUNCATE forge_embeddings` raw-SQL block removed.
- **Multiple `lib/lakebase/*.ts`** — removed `skipDuplicates: true` from every `createMany` call. Postgres/MySQL support that flag; SQLite does not. All call sites already dedupe their input upstream, so dropping the flag is a no-op behavior-wise.

### Model serving

- **`lib/dbx/model-registry.ts`** — added `FORGE_SINGLE_ENDPOINT_MODE=true` branch. When set, whatever single endpoint is configured (known or unknown) is remapped to serve every task tier (reasoning / generation / classification / sql / lightweight). Unknown endpoints fall back to a conservative default template instead of being rejected.

### Build + runtime

- **`scripts/start.sh`** — rewritten: sets `DATABASE_URL=file:$FORGE_DB_PATH`, runs `prisma db push`, starts the server. No Lakebase provisioning, no pgvector, no HNSW, no bootstrap grants, no endpoint validation.
- **`scripts/build-airgap-zip.sh`** — new. Produces two distribution artifacts:
  - `forge-airgap-X.Y.Z.zip` — flat pre-built bundle
  - `forge-airgap-wrapper-X.Y.Z.zip` — small wrapper that splits the bundle into 9MB chunks and reassembles at container start (friendlier to Databricks' per-file upload limits)
  - Downloads the Linux-x64 better-sqlite3 prebuild matching the Databricks Apps runtime Node ABI (currently Node 22 / ABI 127)
  - Cross-installs Linux sharp binaries (`@img/sharp-linux-x64`, `@img/sharp-libvips-linux-x64`) for the Next.js image optimizer
  - Force-overwrites all `@prisma/*` packages from the source `node_modules` (Next.js' tracer trims them to `.mjs` only, breaking the Prisma CLI)
- **`app.yaml`** — stripped to the minimum env surface: `DATABRICKS_WAREHOUSE_ID`, `DATABRICKS_SERVING_ENDPOINT`, and a small set of airgap flags. Resource bindings and user-API scopes are attached via the Databricks Apps UI instead of being baked into the file.
- **`next.config.ts`** — added `better-sqlite3`, `@prisma/adapter-better-sqlite3`, `@prisma/client` to `serverExternalPackages`; removed `pg`. TypeScript and ESLint errors are skipped during build so pre-existing upstream type issues don't block the airgap build.
- **`package.json`** — removed `pg`, `@prisma/adapter-pg`, `@types/pg`; added `better-sqlite3`, `@prisma/adapter-better-sqlite3`, `@types/better-sqlite3`.

### Documentation

- **`AIRGAP_DEPLOY.md`** — new customer-facing deployment guide. UI-first flow, troubleshooting table covering OAuth scopes, rate limits, Node ABI, and endpoint input-token limits.
- **`resources.json.template`** — new. Optional CLI payload for `databricks apps update --json` when scripting deploys instead of clicking through the UI.

## Disabled features

The following upstream features still exist in the UI but will error on click — intentional, and documented in `AIRGAP_DEPLOY.md`:

- Semantic search / Ask Forge RAG / Knowledge Base (all require the embedding endpoint, which we don't bind)
- Genie Space deploy, dashboard deploy, notebook export, AI catalog comment apply (all require workspace `CAN_MANAGE`, which this build does not request)

## Known caveats

- **SQLite is ephemeral.** Discovery runs persist within a container lifetime but are wiped on restart/redeploy. Acceptable for the evaluation loop this build is designed for.
- **Node ABI pinning.** Native binaries are compiled against Node 22 (ABI 127). If Databricks Apps upgrades its Node major version, rebuild with `TARGET_NODE_ABI=<abi> bash scripts/build-airgap-zip.sh`.
- **Pay-per-token rate limits.** The bundled `app.yaml` sets `LLM_MAX_CONCURRENT=2`. Raise for provisioned-throughput endpoints, lower if you see `REQUEST_LIMIT_EXCEEDED` 429s.
