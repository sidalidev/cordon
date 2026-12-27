// tools/update-manifest.mjs: update.json of a release, and the Ed25519 signatures of the Mac zip.
//
//   node --test tools/update-manifest.test.mjs

import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { publicKeyBase64, signFile, verifyFile, verifyBytes, sha256File, releaseMessage } from "./update-manifest.mjs";

const TOOL = path.join(path.dirname(fileURLToPath(import.meta.url)), "update-manifest.mjs");

function folder(t) {
  const d = mkdtempSync(path.join(tmpdir(), "cordon-manifest-"));
  t.after(() => rmSync(d, { recursive: true, force: true }));
  return d;
}

const keyPem = () => generateKeyPairSync("ed25519").privateKey.export({ type: "pkcs8", format: "pem" });

test("Ed25519: a signed zip verifies, a changed byte or another key does not", (t) => {
  const dir = folder(t);
  const zip = path.join(dir, "cordon-mac-0.1.0.zip");
  writeFileSync(zip, Buffer.alloc(4096, 7));
  const key = keyPem();
  const pub = publicKeyBase64(key);
  assert.equal(Buffer.from(pub, "base64").length, 32);
  const sig = signFile(zip, key);
  assert.equal(Buffer.from(sig, "base64").length, 64);
  assert.equal(verifyFile(zip, sig, pub), true);
  assert.equal(verifyFile(zip, sig, publicKeyBase64(keyPem())), false);
  const changed = Buffer.alloc(4096, 7);
  changed[100] = 8;
  writeFileSync(zip, changed);
  assert.equal(verifyFile(zip, sig, pub), false);
  assert.equal(verifyFile(zip, sig, "short"), false);
});

test("RFC 8032 test 1: the public key and the signature of the empty message", (t) => {
  const dir = folder(t);
  // Secret key of RFC 8032, section 7.1, test 1, in PKCS#8.
  const seed = Buffer.from("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", "hex");
  const pem = `-----BEGIN PRIVATE KEY-----\n${Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), seed]).toString("base64")}\n-----END PRIVATE KEY-----\n`; // gitleaks:allow (the test key printed in the RFC)
  assert.equal(Buffer.from(publicKeyBase64(pem), "base64").toString("hex"), "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
  const empty = path.join(dir, "empty");
  writeFileSync(empty, "");
  // The same bytes mac/CordonUpdate checks with CryptoKit (testSignaturesFromTheReleaseScriptVerify).
  assert.equal(
    Buffer.from(signFile(empty, pem), "base64").toString("hex"),
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
  );
});

test("release message: the bytes Update.releaseMessage of the Mac signs too", () => {
  const zeros = (n) => "0".repeat(n);
  const m = releaseMessage({ version: "0.1.1", build: 2, sha256: zeros(64), size: 5000, cdhashes: ["bb" + zeros(38), "aa" + zeros(38)] });
  assert.equal(m.toString("utf8"), `cordon-mac-release-v1\n0.1.1\n2\n${zeros(64)}\n5000\naa${zeros(38)},bb${zeros(38)}`);
});

test("command line: writes update.json, refuses another key", (t) => {
  const dir = folder(t);
  const zip = path.join(dir, "cordon-mac-0.1.0.zip");
  const notes = path.join(dir, "notes.md");
  const key = path.join(dir, "key.pem");
  writeFileSync(zip, "zip bytes");
  writeFileSync(notes, "**New**\n\n- Automatic updates.\n");
  const pem = keyPem();
  writeFileSync(key, pem);
  const arm = "fd16e039dcea8eb47176ec66a47a18f8aa7e2389";
  const intel = "7f70f806ac55a1b5af69cfc1bd2676051b774b2d";
  const run = ({ version = "0.1.0", out = "out", pub = publicKeyBase64(pem), cdhashes = `${arm},${intel}`, more = [] } = {}) =>
    execFileSync(process.execPath, [
      TOOL, "--version", version, "--out", path.join(dir, out), "--notes", notes,
      "--zip", zip, "--mac-build", "1", "--cdhashes", cdhashes, "--key", key, "--public-key", pub, ...more,
    ], { stdio: "pipe" });
  run();
  const m = JSON.parse(readFileSync(path.join(dir, "out/update.json"), "utf8"));
  assert.deepEqual(Object.keys(m), ["version", "mac", "notes", "published"]);
  assert.equal(m.version, "0.1.0");
  assert.equal(m.mac.version, "0.1.0");
  assert.equal(m.mac.build, 1);
  assert.equal(m.mac.size, 9);
  assert.equal(m.mac.sha256, sha256File(zip));
  assert.equal(verifyFile(zip, m.mac.ed25519, publicKeyBase64(pem)), true);
  assert.equal(m.notes, "**New**\n\n- Automatic updates.");
  assert.equal(m.mac.minimumSystemVersion, "14.0");
  // The address GitHub gives the file of a release, the only one the Mac app accepts.
  assert.equal(m.mac.url, "https://github.com/sidalidev/cordon/releases/download/v0.1.0/cordon-mac-0.1.0.zip");
  assert.ok(!Number.isNaN(Date.parse(m.published)));
  // The release signature binds the zip to the code of the app inside, as the Mac installer checks.
  assert.deepEqual(m.mac.cdhashes, [intel, arm]);
  const message = releaseMessage({ version: "0.1.0", build: 1, sha256: m.mac.sha256, size: m.mac.size, cdhashes: [arm, intel] });
  assert.equal(verifyBytes(message, m.mac.releaseEd25519, publicKeyBase64(pem)), true);
  assert.equal(verifyBytes(releaseMessage({ version: "0.1.0", build: 1, sha256: m.mac.sha256, size: m.mac.size, cdhashes: [arm] }),
    m.mac.releaseEd25519, publicKeyBase64(pem)), false);

  // For the tests on this computer, the same path on a local server; nothing else that is not https.
  run({ out: "local", more: ["--base", "http://127.0.0.1:7712/sidalidev/cordon/releases/download"] });
  assert.equal(JSON.parse(readFileSync(path.join(dir, "local/update.json"), "utf8")).mac.url,
    "http://127.0.0.1:7712/sidalidev/cordon/releases/download/v0.1.0/cordon-mac-0.1.0.zip");
  for (const base of ["http://example.org/releases", "http://localhost:7712/releases", "ftp://example.org", "https://example.org/?x=1", "https://user@example.org"]) {
    assert.throws(() => run({ out: "bad", more: ["--base", base] }), base);
  }

  // Malformed or missing hashes: nothing is written.
  for (const cdhashes of ["", "zz", `${arm},${arm}`, "ab".repeat(32)]) {
    assert.throws(() => run({ out: "bad", cdhashes }));
  }
  assert.throws(() => readFileSync(path.join(dir, "bad/update.json")));

  // Signed with a key the Mac app does not know: nothing is written.
  assert.throws(() => run({ out: "other", pub: publicKeyBase64(keyPem()) }));
  assert.throws(() => readFileSync(path.join(dir, "other/update.json")));
  // A zip not named after the version.
  assert.throws(() => run({ version: "0.1.1", out: "other" }));
});
