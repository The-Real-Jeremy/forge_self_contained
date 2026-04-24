# Databricks Forge — Airgapped Deployment

This is a **self-contained, pre-built** build of Databricks Forge for
airgapped / restricted workspaces. No network access is required at deploy
time: Node dependencies, the Prisma SQLite engine, and Linux native
binaries (better-sqlite3, sharp) are all bundled inside.

## What this build does and doesn't do

**Works out of the box**
- Unity Catalog metadata discovery
- LLM-powered use case generation, scoring, domain clustering
- Business value analysis, roadmap phasing, stakeholder mapping
- All results rendered in the UI (`/runs/<runId>`, `/business-value`)

**Disabled / will error when clicked**
- Lakebase auto-provisioning — replaced with local SQLite (ephemeral)
- Embedding / semantic search / knowledge base RAG (no embedding endpoint)
- Genie Space deploy, dashboard deploy, notebook export (need workspace
  "Can manage")
- AI catalog comment apply (need workspace "Can manage")

> **Ephemeral state.** The SQLite database lives at `/tmp/forge.db` on the
> app container's local disk. It is wiped every time the app restarts or
> redeploys. Discovery results persist within a session but not across
> restarts. This is acceptable for an evaluation / demo loop.

## Prerequisites in the target workspace

1. **Databricks Apps** enabled in the workspace.
2. **One SQL Warehouse** — **Serverless, Pro, or Classic all work**. The
   app calls the SQL Statement Execution REST API, which is
   warehouse-type-agnostic. The app service principal needs only "Can use"
   on the warehouse.
3. **One chat serving endpoint** with a generous input-token limit. The app
   service principal needs only "Can query" on the endpoint.

   > **Endpoint sizing matters.** Use case generation sends prompts in the
   > 10k–30k input-token range (schema markdown + industry context + batched
   > tables). Pick an endpoint whose effective input context supports at
   > least ~30k tokens. If your endpoint's FMAPI has a small input
   > guardrail (`max_model_len` < 16k) the pipeline will fail partway with
   > `Use case generation failed for all model requests`.
   >
   > Known-good defaults (tested end-to-end): `databricks-gpt-5-4`,
   > `databricks-llama-4-maverick`, `databricks-claude-opus-4-6`. Some
   > workspaces ship `databricks-claude-sonnet-4-6` with an 8k input
   > guardrail — check before relying on it.
4. User grants: the logged-in users need `USE CATALOG` / `USE SCHEMA` /
   `SELECT` on the UC schemas they want to discover.

No other resources — no Lakebase, no embedding endpoint, no workspace-write
permissions.

## Where to set the warehouse and endpoint

**Edit `app.yaml`** — look for the two lines marked `# <-- EDIT ME`:

```yaml
resources:
  - name: sql-warehouse
    sql_warehouse:
      id: "<YOUR_WAREHOUSE_ID>"        # <-- EDIT ME
      permission: "CAN_USE"

  - name: serving-endpoint
    serving_endpoint:
      name: "databricks-gpt-oss-120b"  # <-- EDIT ME
      permission: "CAN_QUERY"
```

Change either value and redeploy:

```bash
databricks apps deploy forge-airgap \
  --source-code-path /Workspace/<user>/forge-airgap
```

Permissions (`CAN_USE` on warehouse, `CAN_QUERY` on endpoint) are granted
automatically because they're declared inline. No separate `databricks apps
update` step is required unless you're also changing the user-API scopes
(see step 4 of Deploy for that one-time setup).

## Concurrency and rate limits

The bundled `app.yaml` sets `LLM_MAX_CONCURRENT=2` to stay under typical
pay-per-token rate limits. Forge fires parallel LLM calls across pipeline
steps (use case gen, scoring, SQL gen, business value passes), and pay-
per-token endpoints commonly have output-tokens-per-minute caps that are
easy to exceed with higher concurrency.

- **If you see `REQUEST_LIMIT_EXCEEDED` 429s in the UI or prompt logs**:
  lower `LLM_MAX_CONCURRENT` to `1`, or move to a provisioned-throughput
  endpoint.
- **If your endpoint has PT or a generous rate budget**: raise to 4 or 8
  for faster pipelines.

## Two zip formats

You'll find two archives in the drop:

| File | Use case |
| --- | --- |
| `forge-airgap-<version>.zip` | Single flat zip of the whole pre-built app. Unpack the contents directly into a workspace files directory (e.g. `/Workspace/<user>/forge-airgap/`) and deploy. Simplest, but has many small files — best for direct workspace-file uploads. |
| `forge-airgap-wrapper-<version>.zip` | Small wrapper with a tar.gz split into ~9MB chunks plus a `bootstrap.sh` that reassembles and untars at container start. Best when the workspace has strict per-file upload limits or when syncing via CLI. |

Both are interchangeable. Use whichever fits your upload path. Below uses
the **wrapper** form because it's friendlier to `databricks sync`.

## Deploy via UI (simplest — no file editing)

No edits to `app.yaml` are required. The config references two resource
names (`sql-warehouse` and `serving-endpoint`) which you'll attach in the
UI.

1. **Upload and extract** the zip into a workspace files directory.
2. In the Databricks UI, create a new App and point its **source code
   path** at the extracted folder.
3. In the app's **Resources** section, add two resources — the names
   must match exactly:

   | Resource name | Type | Bind to | Permission |
   | --- | --- | --- | --- |
   | `sql-warehouse` | SQL warehouse | Your warehouse (any type) | `CAN_USE` |
   | `serving-endpoint` | Serving endpoint | Your chat endpoint | `CAN_QUERY` |

4. In the **Authorization** section, add these six user-API scopes
   (they don't come from `app.yaml`):

   - `sql`
   - `catalog.catalogs:read`
   - `catalog.schemas:read`
   - `catalog.tables:read`
   - `files.files`
   - `dashboards.genie`

5. Click **Deploy**.

6. Open the app URL. First-time users see an OAuth consent listing the
   six scopes — approve.

To switch the warehouse or chat endpoint later: go back to the Resources
tab, re-bind, and redeploy. No file edits needed.

## Deploy via CLI (wrapper form)

1. **Upload** the wrapper zip to the customer workspace. Either:
   - Copy to a Unity Catalog volume, then copy out to workspace files, **or**
   - Upload directly to workspace files.

2. **Unzip** into a workspace directory:

   ```bash
   cd /Workspace/<user>/
   unzip forge-airgap-wrapper-<version>.zip
   # This creates ./forge-airgap-wrapper-<version>/
   ```

3. **Create the app** (once):

   ```bash
   databricks apps create forge-airgap
   ```

4. **Edit `app.yaml`** — set the warehouse ID and chat endpoint name
   (two lines marked `# <-- EDIT ME`). Resources and their permissions
   come from that file; no separate `databricks apps update --resources`
   call is needed for them.

5. **Set user-API scopes on the app** (one-time; needed for SQL OBO):

   ```bash
   databricks apps update forge-airgap --json @resources.json.template
   ```

   The bundled `resources.json.template` includes both the scopes (`sql`,
   `catalog.*:read`, `files.files`, `dashboards.genie`) and a duplicate
   of the resource bindings for convenience. **Without the `sql` scope
   you'll see `OAuth token does not have required scopes: sql` (HTTP 403)
   the first time the app tries to query the warehouse.** Scopes persist
   across deploys, so this is a one-time step per app.

6. **Deploy**:

   ```bash
   databricks apps deploy forge-airgap \
     --source-code-path /Workspace/<user>/forge-airgap-wrapper-<version>
   ```

7. **Verify**. Open the app URL (printed in step 3's output). Home page
   should render. Hit `/api/health` — expect `"status": "healthy"` once
   both resource bindings are active and the SQL warehouse is running.

## Running a discovery

1. Go to `/configure`.
2. Enter a business name, pick a UC scope (e.g. `main.sales`), pick an
   industry, set priorities.
3. Click **Discover Usecases**. The 10-step pipeline runs; progress
   streams in real time.
4. When complete, browse `/runs/<runId>` for scored use cases and
   `/business-value` for the financial quantification, roadmap, and
   executive synthesis.

## Configuration reference

The app reads these env vars — all injected automatically by the Apps
platform from the resource bindings defined in `app.yaml`.

| Variable | Meaning |
| --- | --- |
| `DATABRICKS_HOST` | Platform-injected workspace URL |
| `DATABRICKS_CLIENT_ID` / `_SECRET` | Platform-injected service principal |
| `DATABRICKS_WAREHOUSE_ID` | From `sql-warehouse` resource binding |
| `DATABRICKS_SERVING_ENDPOINT` | From `serving-endpoint` resource binding |
| `FORGE_SINGLE_ENDPOINT_MODE` | `true` — one endpoint serves every task tier |
| `FORGE_DB_PATH` | SQLite file location; default `/tmp/forge.db` |

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Home page 500 on first load | SQLite schema not yet pushed | Check app logs — `prisma db push` runs at startup; wait ~10s |
| `OAuth token does not have required scopes: sql` (HTTP 403) | `user_api_scopes` not set on the app | Apply `resources.json.template` (see step 4) and redeploy |
| Still seeing `Invalid scope, required scopes: sql` after applying scopes | Browser has a cached OBO token minted before the scopes changed | Open the app in an incognito window, or visit `<app-url>/.auth/logout` then sign back in. Each user has to re-consent once after a scope change. |
| "SQL Warehouse is not responding" | Warehouse is stopped / paused | Start the warehouse, or wait for auto-start on first query (serverless) |
| "Failed to connect to warehouse" on `/api/health` | `sql-warehouse` resource not bound | Check the Resources tab |
| "Model serving request failed" | `serving-endpoint` resource not bound | Check the Resources tab |
| "USE CATALOG denied" during discovery | Logged-in user lacks UC grants | Grant `USE CATALOG` / `USE SCHEMA` / `SELECT` |
| Use cases look thin / generic | One LLM endpoint serves every tier in airgapped mode | Expected — customers wanting higher fidelity can bind additional serving endpoints later and flip `FORGE_SINGLE_ENDPOINT_MODE=false` |
| `Use case generation failed for all model requests` and prompt logs show `max_model_len` / `decoder prompt ... longer than` errors | Bound endpoint has a small input-token guardrail | Rebind `serving-endpoint` to a larger-context endpoint (see Prerequisites) and redeploy. No code change needed. |
| App logs show native binary errors (`Mach-O`, `not valid`) | Wrong arch — build was produced for the wrong OS | Rebuild from source on a Linux-targeting host (the build script downloads the Linux prebuild) |
| `Module did not self-register: ...better_sqlite3.node` / `/api/health` shows `database: error` while `warehouse: ok` | Node ABI mismatch between the build host and the Apps runtime | The Apps runtime is currently on **Node 22 (ABI 127)**. The build script downloads the Node 22 prebuild by default. If Apps upgrades Node, rebuild with `TARGET_NODE_ABI=<abi> bash scripts/build-airgap-zip.sh` |

View logs:

```bash
databricks apps logs forge-airgap --follow
```

## Deployment tested on

The zip was built and smoke-tested against a reference deployment:

- Workspace: `e2-demo-field-eng.cloud.databricks.com`
- App name: `forge-airgap-test`
- Warehouse: `Shared Unity Catalog Serverless`
- Endpoint: `databricks-claude-sonnet-4-6`

The deployment came up with `App has status: App is running` and returned
the expected OAuth redirect on the root path. Your airgapped deployment
should behave identically.
