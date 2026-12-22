// Cross-checks the Swift device proof against the pinned OpenClaw release's
// own payload builder and Ed25519 verifier. Local files only; it never talks
// to a Gateway.
//
// Usage:
//   INHOBOT_SIGNATURE_FIXTURE=.build/sig-fixture.json swift test --filter SignatureFixtureTests
//   node Scripts/verify-signature-against-openclaw.mjs <openclaw-release>/dist .build/sig-fixture.json
//
// It finds the functions by name (bundle export letters change per release).

import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [distDir, fixturePath] = process.argv.slice(2);
if (!distDir || !fixturePath) {
  console.error("usage: node verify-signature-against-openclaw.mjs <openclaw dist dir> <fixture.json>");
  process.exit(2);
}

async function findExport(prefix, functionName) {
  for (const file of readdirSync(distDir)) {
    if (!file.startsWith(prefix) || !file.endsWith(".mjs")) continue;
    const mod = await import(pathToFileURL(join(distDir, file)).href);
    const fn = Object.values(mod).find((value) => typeof value === "function" && value.name === functionName);
    if (fn) return { fn, file };
  }
  throw new Error(`${functionName} not found in ${prefix}*.mjs`);
}

const fixture = JSON.parse(readFileSync(fixturePath, "utf8"));
const { fn: buildV3, file: authFile } = await findExport("device-auth-", "buildDeviceAuthPayloadV3");
const { fn: verify, file: sigFile } = await findExport("ed25519-signature-", "verifyEd25519Signature");

const payload = buildV3(fixture.fields);
const payloadMatches = payload === fixture.swiftPayload;
const signatureValid = verify({
  publicKey: fixture.device.publicKey,
  payload,
  signatureBase64Url: fixture.device.signature,
});
// deriveDeviceIdFromPublicKey: sha256 over the raw base64url-decoded key.
const derivedId = createHash("sha256").update(Buffer.from(fixture.device.publicKey, "base64url")).digest("hex");
const deviceIdMatches = derivedId === fixture.device.id;

console.log(JSON.stringify({ authModule: authFile, signatureModule: sigFile, payloadMatches, signatureValid, deviceIdMatches }, null, 2));
process.exit(payloadMatches && signatureValid && deviceIdMatches ? 0 : 1);
