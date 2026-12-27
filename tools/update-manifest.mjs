#!/usr/bin/env node
// Writes update.json, the update manifest of a release (docs/UPDATES.md), read by the Mac app:
//   mac       version, build, url, SHA-256, size, Ed25519 signature of the zip, code directory
//             hashes of the app in the zip and the Ed25519 signature of the release, minimum macOS
// There is no android entry: the Android app has no network permission, and gets its updates
// through Obtainium, from the same GitHub releases.
//
//   node tools/update-manifest.mjs --version 0.1.0 --out <dir> --notes <notes.md>
//        --zip <cordon-mac-0.1.0.zip> --mac-build 1 --min-macos 14.0 --cdhashes <hex,hex>
//        --key <Ed25519 private key, PEM> --public-key <base64, Update.publicKey of mac/CordonUpdate>
//        [--base https://github.com/sidalidev/cordon/releases/download]
//
// The zip's address is <base>/v<version>/<name of the zip>, the one GitHub gives a release file.
// --base is https, or http://127.0.0.1:<port> for the tests on this computer (mac/tools/e2e-update.sh).
//
// The private key only signs here, on the computer that publishes; it is never in the repository or
// on GitHub. The signature is checked again with --public-key (Update.publicKey of
// mac/CordonUpdate) before anything is written, so a release signed with another key fails here
// rather than on every Mac.

import { createHash, createPrivateKey, createPublicKey, sign, verify } from "node:crypto";
import { readFileSync, writeFileSync, statSync, mkdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const DEFAULT_BASE = "https://github.com/sidalidev/cordon/releases/download";
const RE_VERSION = /^\d{1,4}\.\d{1,4}\.\d{1,4}$/;
const RE_HEX40 = /^[0-9a-f]{40}$/;
const RE_BASE = /^(https:\/\/[a-z0-9.-]+|http:\/\/127\.0\.0\.1:\d{1,5})(\/[A-Za-z0-9._-]+)*$/;
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

export const sha256File = (file) => createHash("sha256").update(readFileSync(file)).digest("hex");

/** The public key of an Ed25519 private key (PEM): base64 of the 32 raw bytes, as the Mac app holds it. */
export function publicKeyBase64(privatePem) {
  const der = createPublicKey(createPrivateKey(privatePem)).export({ type: "spki", format: "der" });
  return der.subarray(der.length - 32).toString("base64");
}

/** Ed25519 signature of a file's bytes, base64: what the Mac app and its installer check. */
export function signFile(file, privatePem) {
  return sign(null, readFileSync(file), createPrivateKey(privatePem)).toString("base64");
}

/** Checks an Ed25519 signature of bytes against a raw public key in base64. */
export function verifyBytes(bytes, signatureB64, publicB64) {
  const raw = Buffer.from(publicB64, "base64");
  if (raw.length !== 32) return false;
  const key = createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: "der", type: "spki" });
  return verify(null, bytes, key, Buffer.from(signatureB64, "base64"));
}

/** Checks an Ed25519 signature of a file against a raw public key in base64. */
export const verifyFile = (file, signatureB64, publicB64) => verifyBytes(readFileSync(file), signatureB64, publicB64);

/**
 * What the release signature covers (Update.releaseMessage of mac/CordonUpdate, byte for byte): the
 * zip, and the code directory hashes of the app it must unpack to, one per architecture. The
 * installer refuses an app whose code is not one of them.
 */
export function releaseMessage({ version, build, sha256, size, cdhashes }) {
  return Buffer.from(["cordon-mac-release-v1", version, String(build), sha256, String(size), [...cdhashes].sort().join(",")].join("\n"), "utf8");
}

/** The address of a release file: <base>/v<version>/<name>. */
export const fileURL = (base, version, name) => `${base}/v${version}/${name}`;

/** update.json: the newest version on top, then the Mac entry. */
export function manifest({ version, mac, notes, published = new Date() }) {
  return {
    version,
    mac: {
      version: mac.version,
      build: mac.build,
      url: mac.url,
      sha256: mac.sha256,
      size: mac.size,
      ed25519: mac.ed25519,
      cdhashes: mac.cdhashes,
      releaseEd25519: mac.releaseEd25519,
      minimumSystemVersion: mac.minimumSystemVersion,
    },
    notes,
    published: published.toISOString(),
  };
}

function main(argv) {
  const opt = (name, fallback) => {
    const i = argv.indexOf("--" + name);
    if (i >= 0 && i + 1 < argv.length) return argv[i + 1];
    if (fallback !== undefined) return fallback;
    throw new Error(`--${name} is required`);
  };
  const version = opt("version");
  const base = opt("base", DEFAULT_BASE).replace(/\/+$/, "");
  const zip = opt("zip");
  const build = Number(opt("mac-build"));
  const minimumSystemVersion = opt("min-macos", "14.0");
  const out = opt("out");
  const notes = readFileSync(opt("notes"), "utf8").trim();
  const keyPem = readFileSync(opt("key"), "utf8");
  const expectedPublic = opt("public-key");
  const cdhashes = opt("cdhashes").toLowerCase().split(",").map((h) => h.trim()).filter(Boolean);

  if (!RE_VERSION.test(version)) throw new Error("--version: x.y.z expected");
  if (!RE_BASE.test(base)) throw new Error("--base: https://host/path expected (or http://127.0.0.1:port/path for tests)");
  if (!Number.isInteger(build) || build <= 0) throw new Error("--mac-build: a positive integer expected");
  if (!/^\d{1,3}(\.\d{1,3}){0,2}$/.test(minimumSystemVersion)) throw new Error("--min-macos: a macOS version expected");
  if (path.basename(zip) !== `cordon-mac-${version}.zip`) throw new Error(`the zip must be named cordon-mac-${version}.zip`);
  if (cdhashes.length < 1 || cdhashes.length > 4 || !cdhashes.every((h) => RE_HEX40.test(h)) || new Set(cdhashes).size !== cdhashes.length) {
    throw new Error("--cdhashes: 1 to 4 distinct code directory hashes of 40 hex characters expected");
  }
  if (publicKeyBase64(keyPem) !== expectedPublic) throw new Error("this private key does not match Update.publicKey of the Mac app");

  const ed25519 = signFile(zip, keyPem);
  if (!verifyFile(zip, ed25519, expectedPublic)) throw new Error("the Ed25519 signature does not verify");

  const published = new Date();
  const sha256 = sha256File(zip);
  const size = statSync(zip).size;
  const message = releaseMessage({ version, build, sha256, size, cdhashes });
  const releaseEd25519 = sign(null, message, createPrivateKey(keyPem)).toString("base64");
  if (!verifyBytes(message, releaseEd25519, expectedPublic)) throw new Error("the release signature does not verify");
  const mac = { version, build, url: fileURL(base, version, path.basename(zip)), sha256, size, ed25519, cdhashes: [...cdhashes].sort(), releaseEd25519, minimumSystemVersion };
  mkdirSync(out, { recursive: true });
  writeFileSync(path.join(out, "update.json"), JSON.stringify(manifest({ version, mac, notes, published }), null, 2) + "\n");
  console.log(`update.json written in ${out} (zip signed, signature checked)`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    main(process.argv.slice(2));
  } catch (e) {
    console.error("update-manifest: " + e.message);
    process.exit(1);
  }
}
