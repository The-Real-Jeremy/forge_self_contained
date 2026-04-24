# Forge — Self-Contained (Airgapped Build)

**Fork of [Databricks Forge](https://github.com/althrussell/databricks-forge) adapted for airgapped Databricks workspaces.** All runtime dependencies are pre-built into a single zip — no package downloads at deploy time, no Lakebase, minimum two workspace resources (one SQL warehouse, one chat serving endpoint).

## Quick start

1. Download the latest **`forge-airgap-wrapper-X.Y.Z.zip`** from the [Releases page](../../releases).
2. Extract into a workspace files directory in the target Databricks workspace.
3. Follow **[AIRGAP_DEPLOY.md](AIRGAP_DEPLOY.md)** — UI deploy flow takes about 5 minutes end to end.

## What changed vs upstream

See **[CHANGES.md](CHANGES.md)** for the full list. Short version:

- **Persistence**: Lakebase (Postgres + pgvector) → local SQLite via `@prisma/adapter-better-sqlite3`. Ephemeral on each restart.
- **Resources**: reduced to two — one SQL warehouse (`CAN_USE`) and one chat serving endpoint (`CAN_QUERY`). No embedding endpoint, no workspace-write permissions.
- **Model registry**: single-endpoint mode remaps one endpoint across every task tier.
- **Build**: new `scripts/build-airgap-zip.sh` produces a pre-built zip with Linux-x64 native binaries (better-sqlite3, sharp) for the Databricks Apps runtime (Node 22).
- **Startup**: `scripts/start.sh` rewritten — no Lakebase provisioning, no pgvector, no endpoint validation.

## What does and doesn't work in airgapped mode

**Works**: Unity Catalog metadata discovery, LLM-powered use case generation, scoring, domain clustering, business value analysis, roadmap phasing, stakeholder mapping, results UI.

**Disabled** (errors on click, UI unchanged): Genie Space deploy, dashboard deploy, notebook export, AI catalog comment apply, semantic search / RAG / knowledge base — all require workspace `CAN_MANAGE` or an embedding endpoint we don't ship.

## License

This fork inherits the upstream [Databricks License](LICENSE). Original copyright Databricks, Inc. 2024-2026. See [NOTICE](NOTICE) for third-party attributions.

## Support

This is a community fork for airgapped deployments. Not an official Databricks product. Not supported by Databricks. Use at your own risk — see [NOTICE](NOTICE) and the upstream [README](https://github.com/althrussell/databricks-forge).
