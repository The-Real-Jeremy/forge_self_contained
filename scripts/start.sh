#!/bin/sh
# Databricks Forge — airgapped / SQLite startup script
#
# Stripped-down replacement for the upstream Lakebase-based start.sh:
#   - No Lakebase provisioning
#   - No pgvector / HNSW / databricks_auth extension setup
#   - No bootstrap-user grants, no native password role creation
#   - No benchmark seed, no endpoint validation
#   - Persists state in a local SQLite file (ephemeral on Apps)
#   - Expects exactly one SQL warehouse (DATABRICKS_WAREHOUSE_ID) and one
#     chat serving endpoint (DATABRICKS_SERVING_ENDPOINT)

set -e

FORGE_DB_PATH="${FORGE_DB_PATH:-/tmp/forge.db}"
export DATABASE_URL="file:${FORGE_DB_PATH}"

echo "[startup] Airgapped mode: SQLite at $FORGE_DB_PATH"

PRISMA_BIN="./node_modules/.bin/prisma"
if [ -x "$PRISMA_BIN" ]; then
  echo "[startup] Running prisma db push against $DATABASE_URL ..."
  DATABASE_URL="$DATABASE_URL" "$PRISMA_BIN" db push --accept-data-loss
  echo "[startup] Schema sync complete."
else
  echo "[startup] WARNING: prisma CLI not found — assuming DB already initialised."
fi

export PORT="${DATABRICKS_APP_PORT:-${PORT:-8000}}"
echo "[startup] Starting server on port $PORT..."

if [ -f ".prebuilt" ]; then
  echo "[startup] Pre-built / zero-egress deployment detected."
else
  cd .next/standalone
fi

export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=4096}"
echo "[startup] Node heap limit: $NODE_OPTIONS"

exec node server.js
