#!/usr/bin/env bash
# Build a fully self-contained zip for airgapped deployment.
#
# Output: forge-airgap-<version>.zip in the repo root.
# The zip unpacks to a directory containing everything a Databricks App needs:
#   app.yaml, scripts/start.sh, pre-built Next.js standalone bundle,
#   node_modules (runtime only, with Linux native binaries), prisma CLI,
#   schema.prisma, and a .prebuilt marker.
#
# Target environment: Databricks Apps runtime = Linux x64 (Node 20).
# The customer uploads the zip, unpacks it into a workspace files directory
# (or a volume and then copies to workspace files), and runs:
#   databricks apps deploy <app-name> --source-code-path /Workspace/.../forge-airgap
#
# No network access is needed on the target side — everything is bundled.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

PKG_VERSION=$(node -p "require('./package.json').version")
STAGE_DIR=".deploy-airgap"
OUT_ZIP="forge-airgap-${PKG_VERSION}.zip"

echo "[build] Cleaning previous stage..."
rm -rf "$STAGE_DIR" "$OUT_ZIP" "forge-airgap-wrapper-${PKG_VERSION}" "forge-airgap-wrapper-${PKG_VERSION}.zip"
mkdir -p "$STAGE_DIR"

# ---------------------------------------------------------------------------
# Step 1: Ensure Linux sharp binaries are installed (Next.js image optimizer)
#
# npm sometimes prunes --no-save installs when it dedupes on the next
# install. Use --save-optional so the packages stay in node_modules for the
# rest of the build, then remove from package.json via a targeted trim later.
# ---------------------------------------------------------------------------
echo "[build] Installing Linux sharp binaries (cross-platform)..."
npm install --no-audit --no-fund --force --save-optional \
  @img/sharp-linux-x64@latest @img/sharp-libvips-linux-x64@latest >/dev/null 2>&1 || \
  echo "[build]   WARNING: sharp linux binaries install failed — Next.js image optimizer may fail at runtime."

# ---------------------------------------------------------------------------
# Step 2: Ensure Linux better-sqlite3 prebuild is downloaded
#
# Databricks Apps runtime currently runs Node 22 (ABI 127). If you deploy
# the bundle to a runtime with a different Node major version, override
# TARGET_NODE_ABI before invoking this script.
# ---------------------------------------------------------------------------
echo "[build] Fetching Linux better-sqlite3 prebuild..."
NODE_ABI="${TARGET_NODE_ABI:-127}"               # 127 = Node 22, 115 = Node 20
BS3_VERSION=$(node -p "require('./node_modules/better-sqlite3/package.json').version")
BS3_DIR="node_modules/better-sqlite3"
BS3_LINUX_DIR="$BS3_DIR/build/Release-linux-x64"
echo "[build]   target Node ABI: $NODE_ABI (build runtime is $(node -p 'process.versions.modules'))"

mkdir -p "$BS3_LINUX_DIR"
PREBUILD_URL="https://github.com/WiseLibs/better-sqlite3/releases/download/v${BS3_VERSION}/better-sqlite3-v${BS3_VERSION}-node-v${NODE_ABI}-linux-x64.tar.gz"
echo "[build]   $PREBUILD_URL"

if ! curl -fsSL "$PREBUILD_URL" -o "$BS3_LINUX_DIR/prebuild.tar.gz"; then
  echo "[build] WARNING: Could not fetch better-sqlite3 Linux prebuild — build may fail on Databricks Apps."
else
  tar -xzf "$BS3_LINUX_DIR/prebuild.tar.gz" -C "$BS3_LINUX_DIR"
  rm -f "$BS3_LINUX_DIR/prebuild.tar.gz"
  # The prebuild contains build/Release/better_sqlite3.node; flatten it.
  if [ -f "$BS3_LINUX_DIR/build/Release/better_sqlite3.node" ]; then
    mv "$BS3_LINUX_DIR/build/Release/better_sqlite3.node" "$BS3_LINUX_DIR/better_sqlite3.node"
    rm -rf "$BS3_LINUX_DIR/build"
  fi
  echo "[build]   better-sqlite3 Linux binary staged."
fi

# ---------------------------------------------------------------------------
# Step 3: Run production build
# ---------------------------------------------------------------------------
echo "[build] Running npm run build..."
npm run build

STANDALONE=".next/standalone"
if [ ! -f "$STANDALONE/server.js" ]; then
  # Next.js nests server.js under the repo's directory name when using an
  # absolute repo path. Find it.
  NESTED=$(find "$STANDALONE" -maxdepth 6 -name "server.js" -not -path "*/node_modules/*" | head -1)
  if [ -n "$NESTED" ]; then
    STANDALONE_APP=$(dirname "$NESTED")
  else
    echo "[build] ERROR: server.js not found under $STANDALONE"
    exit 1
  fi
else
  STANDALONE_APP="$STANDALONE"
fi

# ---------------------------------------------------------------------------
# Step 4: Assemble deploy package
# ---------------------------------------------------------------------------
echo "[build] Assembling $STAGE_DIR..."

# Next.js standalone already contains server.js + traced node_modules
cp -a "$STANDALONE_APP/." "$STAGE_DIR/"

# Public + static assets
if [ -d "public" ]; then cp -a public "$STAGE_DIR/public"; fi
mkdir -p "$STAGE_DIR/.next"
if [ -d ".next/static" ]; then cp -a .next/static "$STAGE_DIR/.next/static"; fi

# Prisma client + CLI + schema (needed for prisma db push at startup)
mkdir -p "$STAGE_DIR/prisma"
cp prisma/schema.prisma "$STAGE_DIR/prisma/"
cp prisma.config.ts "$STAGE_DIR/" 2>/dev/null || true

# Force-overwrite all @prisma/* and prisma packages and their transitive
# deps. Next.js tracing keeps a TRIMMED subset (only .mjs, no .js) of some
# @prisma/* packages — that's fine for the server chunks but breaks the
# Prisma CLI which needs CJS entries. So we overwrite every prisma-related
# package with the full on-disk copy.
echo "[build] Staging full Prisma CLI tree (overwriting Next.js-trimmed copies)..."
PRISMA_DEPS=$(node -e "
const fs=require('fs'),path=require('path');
const nm='node_modules';
const seen=new Set();
function visit(pkg){
  if(seen.has(pkg))return;seen.add(pkg);
  try{
    const p=JSON.parse(fs.readFileSync(path.join(nm,pkg,'package.json'),'utf8'));
    for(const d of Object.keys(p.dependencies||{}))visit(d);
    for(const d of Object.keys(p.optionalDependencies||{}))visit(d);
  }catch{}
}
visit('prisma');
visit('@prisma/client');
visit('@prisma/adapter-better-sqlite3');
visit('better-sqlite3');
console.log([...seen].join(' '));
")
for pkg in $PRISMA_DEPS; do
  [ -d "node_modules/$pkg" ] || continue
  rm -rf "$STAGE_DIR/node_modules/$pkg"
  mkdir -p "$STAGE_DIR/node_modules/$(dirname "$pkg")"
  cp -a "node_modules/$pkg" "$STAGE_DIR/node_modules/$pkg"
done

# Symlink prisma CLI into .bin so scripts/start.sh can invoke it
mkdir -p "$STAGE_DIR/node_modules/.bin"
ln -sf "../prisma/build/index.js" "$STAGE_DIR/node_modules/.bin/prisma"
chmod +x "$STAGE_DIR/node_modules/prisma/build/index.js" 2>/dev/null || true

# Copy sharp Linux binaries explicitly (they get pruned by Next.js tracing)
for shp in @img/sharp-linux-x64 @img/sharp-libvips-linux-x64; do
  if [ -d "node_modules/$shp" ] && [ ! -d "$STAGE_DIR/node_modules/$shp" ]; then
    mkdir -p "$STAGE_DIR/node_modules/$(dirname "$shp")"
    cp -a "node_modules/$shp" "$STAGE_DIR/node_modules/$shp"
  fi
done

# Copy the generated Prisma client so require("@/lib/generated/prisma/client")
# resolves at runtime.
if [ -d "lib/generated/prisma" ]; then
  mkdir -p "$STAGE_DIR/lib/generated"
  cp -a lib/generated/prisma "$STAGE_DIR/lib/generated/prisma"
fi

# Scripts
mkdir -p "$STAGE_DIR/scripts"
cp scripts/start.sh "$STAGE_DIR/scripts/start.sh"
chmod +x "$STAGE_DIR/scripts/start.sh"

# App config and customer-facing deploy guide
cp app.yaml "$STAGE_DIR/app.yaml"
cp AIRGAP_DEPLOY.md "$STAGE_DIR/AIRGAP_DEPLOY.md" 2>/dev/null || true
cp resources.json.template "$STAGE_DIR/resources.json.template" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Step 5: Swap ALL better-sqlite3 native binaries to the Linux prebuild
#
# The adapter package may have its own nested better-sqlite3 copy with a
# separate build/Release/better_sqlite3.node that also needs replacing.
# ---------------------------------------------------------------------------
if [ -f "$BS3_LINUX_DIR/better_sqlite3.node" ]; then
  echo "[build] Installing Linux better-sqlite3 binary into all nested copies..."
  # Find every better_sqlite3.node in the staged tree and overwrite it.
  # Also cover the case where the binary does not exist yet (fresh nested dep).
  while IFS= read -r dir; do
    mkdir -p "$dir/build/Release"
    cp "$BS3_LINUX_DIR/better_sqlite3.node" "$dir/build/Release/better_sqlite3.node"
    echo "[build]   → $dir"
  done < <(find "$STAGE_DIR" -type d -name "better-sqlite3" -not -path "*/build/*")
fi

# ---------------------------------------------------------------------------
# Step 6: Strip macOS-only native binaries (saves size + avoids loader errors)
# ---------------------------------------------------------------------------
echo "[build] Stripping macOS-only native binaries..."
rm -rf "$STAGE_DIR/node_modules/@img/sharp-darwin-"* \
       "$STAGE_DIR/node_modules/@img/sharp-libvips-darwin-"* 2>/dev/null || true

# Remove non-SQLite Prisma WASM compilers (large, unused)
find "$STAGE_DIR" -path "*/@prisma/client*/runtime/*" \
  \( -name "*postgresql*" -o -name "*mysql*" -o -name "*sqlserver*" -o -name "*cockroachdb*" -o -name "*mongodb*" \) \
  -type f -delete 2>/dev/null || true

# Strip TypeScript declarations & the standalone typescript compiler
find "$STAGE_DIR" -path "*/@prisma/client*/runtime/*" \
  \( -name "*.d.ts" -o -name "*.d.mts" \) -type f -delete 2>/dev/null || true
rm -rf "$STAGE_DIR/node_modules/typescript" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Step 7: Write .prebuilt marker
# ---------------------------------------------------------------------------
{
  echo "assembled=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "version=${PKG_VERSION}"
  echo "mode=airgapped-sqlite"
} > "$STAGE_DIR/.prebuilt"

# ---------------------------------------------------------------------------
# Step 8: Produce the zip (full pre-built bundle)
# ---------------------------------------------------------------------------
echo "[build] Zipping $OUT_ZIP..."
cd "$STAGE_DIR"
zip -qr "../$OUT_ZIP" .
cd "$REPO_ROOT"

SIZE=$(du -h "$OUT_ZIP" | cut -f1)
echo "[build] Single-zip package: $OUT_ZIP ($SIZE)"

# ---------------------------------------------------------------------------
# Step 9: Produce a split-archive wrapper for workspace-files deploys
#
# Databricks Apps deploy via `databricks sync` has per-file size limits
# (~10MB effective). A single 300MB+ zip won't sync. The wrapper contains:
#   app.yaml (delegates to scripts/bootstrap.sh)
#   scripts/bootstrap.sh (reassembles bundle.tar.gz, extracts, execs start.sh)
#   bundle.tar.gz.part-aa, ab, ... (9MB chunks)
#   .prebuilt marker
#
# Customers can either:
#   a) Use this wrapper directory directly: databricks sync + apps deploy, or
#   b) Unzip the single $OUT_ZIP into workspace files and deploy that.
# ---------------------------------------------------------------------------
WRAPPER_DIR="forge-airgap-wrapper-${PKG_VERSION}"
WRAPPER_ZIP="forge-airgap-wrapper-${PKG_VERSION}.zip"
echo "[build] Assembling split-archive wrapper..."
rm -rf "$WRAPPER_DIR" "$WRAPPER_ZIP"
mkdir -p "$WRAPPER_DIR/scripts"

# Bootstrap script: reassemble chunks, untar, delegate to start.sh
cat > "$WRAPPER_DIR/scripts/bootstrap.sh" <<'BOOT'
#!/bin/sh
set -e
echo "[bootstrap] Airgapped wrapper — reassembling bundle..."
cat bundle.tar.gz.part-* > bundle.tar.gz
tar xzf bundle.tar.gz
rm -f bundle.tar.gz bundle.tar.gz.part-*
exec sh scripts/start.sh
BOOT
chmod +x "$WRAPPER_DIR/scripts/bootstrap.sh"

# Wrapper app.yaml: same structure as the staged one but command points at
# bootstrap.sh (which extracts the bundle then execs start.sh). Resources
# and env values mirror app.yaml so editing either file has the same effect.
# The WRAPPER's app.yaml is what Databricks Apps reads at deploy time — the
# staged app.yaml is inside the tarball and ignored by the platform.
cat > "$WRAPPER_DIR/app.yaml" <<'YAML'
# Databricks Forge — Airgapped deployment (wrapper / split-archive form)
#
# Attach a SQL warehouse (resource name: sql-warehouse, CAN_USE) and a
# chat serving endpoint (resource name: serving-endpoint, CAN_QUERY) in
# the Apps UI Resources tab. Add the six user-API scopes under the
# Authorization tab. See AIRGAP_DEPLOY.md.

command:
  - "sh"
  - "scripts/bootstrap.sh"

env:
  - name: DATABRICKS_WAREHOUSE_ID
    valueFrom: sql-warehouse
  - name: DATABRICKS_SERVING_ENDPOINT
    valueFrom: serving-endpoint
  - name: FORGE_APP_NAME
    value: "forge-airgap"
  - name: FORGE_SINGLE_ENDPOINT_MODE
    value: "true"
  - name: FORGE_SEED_BENCHMARKS
    value: "false"
  - name: FORGE_DEMO_MODE_ENABLED
    value: "false"
  - name: FORGE_DB_PATH
    value: "/tmp/forge.db"
  - name: LLM_MAX_CONCURRENT
    value: "2"
YAML

# Tar the full staged package, split into 9MB chunks
(cd "$STAGE_DIR" && tar -czf "../$WRAPPER_DIR/bundle.tar.gz" .)
(cd "$WRAPPER_DIR" && split -b 9m bundle.tar.gz bundle.tar.gz.part- && rm bundle.tar.gz)

# .prebuilt marker for the wrapper + copy deploy guide
{
  echo "assembled=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "version=${PKG_VERSION}"
  echo "mode=airgapped-sqlite-wrapper"
} > "$WRAPPER_DIR/.prebuilt"
cp AIRGAP_DEPLOY.md "$WRAPPER_DIR/AIRGAP_DEPLOY.md" 2>/dev/null || true
cp resources.json.template "$WRAPPER_DIR/resources.json.template" 2>/dev/null || true

# Zip the wrapper directory for customer upload-to-volume use case
zip -qr "$WRAPPER_ZIP" "$WRAPPER_DIR"
WSIZE=$(du -h "$WRAPPER_ZIP" | cut -f1)
echo "[build] Wrapper zip: $WRAPPER_ZIP ($WSIZE) — upload to volume, unpack, deploy"
echo "[build] Wrapper dir: $WRAPPER_DIR/ ($(find "$WRAPPER_DIR" -type f | wc -l | tr -d ' ') files) — databricks sync target"
