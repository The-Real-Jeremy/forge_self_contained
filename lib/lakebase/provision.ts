/**
 * Lakebase provisioning — airgapped stub.
 *
 * The upstream module provisions a Lakebase Autoscale project, mints OAuth
 * DB credentials, and exposes pooler/direct endpoints for Prisma. In the
 * airgapped SQLite build none of that is needed, so every export here is a
 * neutral no-op that preserves the original signatures so callers compile.
 *
 * The real Prisma client (lib/prisma.ts) ignores these helpers in airgapped
 * mode and opens a local SQLite file directly.
 */

const LAKEBASE_AUTH_MODES = ["oauth", "native_password"] as const;
export type LakebaseAuthMode = (typeof LAKEBASE_AUTH_MODES)[number];

export function getLakebaseAuthMode(): LakebaseAuthMode {
  return "oauth";
}

export function isNativePasswordMode(): boolean {
  return false;
}

export function isAutoProvisionEnabled(): boolean {
  return false;
}

export function canAutoProvision(): boolean {
  return false;
}

export async function ensureLakebaseProject(): Promise<void> {
  // Airgapped: no Lakebase project to provision.
}

export async function getLakebaseConnectionUrl(): Promise<string> {
  throw new Error("getLakebaseConnectionUrl() is disabled in airgapped mode");
}

export async function getLakebaseConnectionUrls(): Promise<{
  poolerUrl: string;
  directUrl: string;
  tokenGeneration: number;
  tokenExpiresAt: number | null;
}> {
  throw new Error("getLakebaseConnectionUrls() is disabled in airgapped mode");
}

export async function getRuntimeEndpointInfo(): Promise<{
  endpointName: string;
  directHost: string;
  poolerHost: string;
}> {
  return { endpointName: "airgapped-sqlite", directHost: "", poolerHost: "" };
}

export async function refreshDbCredential(): Promise<string> {
  return "";
}

export function invalidateDbCredential(): void {
  // no-op
}

export function getCredentialGeneration(): number {
  return 0;
}

export function getCredentialExpiresAt(): number | null {
  return null;
}
