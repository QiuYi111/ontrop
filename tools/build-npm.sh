#!/bin/sh
# tools/build-npm.sh -- assemble an npm tarball with both macOS binaries.
#
#   ./tools/build-npm.sh            # dist-npm/ontrop-<version>.tgz
#   npm publish dist-npm/ontrop-<version>.tgz
#
# Publishing needs npm auth; this script only builds and smoke-tests the
# package locally.
set -eu
VERSION="${VERSION:-0.4.2}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/dist-npm"
PKG="$OUT/package"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/ontrop-npm.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

cd "$ROOT"
rm -rf "$OUT"
mkdir -p "$PKG/bin" "$PKG/vendor"

for arch in arm64 x86_64; do
  tar -xzf "dist/ontrop-$VERSION-macos-$arch.tar.gz" -C "$TMP"
  cp "$TMP/ontrop-$VERSION-macos-$arch/ontrop" "$PKG/vendor/ontrop-darwin-$arch"
done

cp README.md LICENSE NOTICE "$PKG/"
cp -R "$ROOT/src" "$PKG/src"

cat > "$PKG/bin/ontrop.js" <<'JS'
#!/usr/bin/env node
"use strict";
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

if (process.platform !== "darwin") {
  console.error("ontrop: this npm package ships macOS binaries only; build from source: https://github.com/QiuYi111/ontrop");
  process.exit(1);
}
const arch = process.arch === "arm64" ? "arm64" : process.arch === "x64" ? "x86_64" : null;
if (!arch) {
  console.error("ontrop: unsupported architecture " + process.arch);
  process.exit(1);
}
const bin = path.join(__dirname, "..", "vendor", "ontrop-darwin-" + arch);
try { fs.chmodSync(bin, 0o755); } catch (_) {}
const env = { ...process.env, ONTROP_SOURCE_DIR: path.join(__dirname, "..", "src") };
const r = spawnSync(bin, process.argv.slice(2), { stdio: "inherit", env });
if (r.error) {
  console.error("ontrop: failed to execute " + bin + ": " + r.error.message);
  process.exit(1);
}
process.exit(r.status === null ? 1 : r.status);
JS
chmod +x "$PKG/bin/ontrop.js"

cat > "$PKG/package.json" <<JSON
{
  "name": "ontrop",
  "version": "$VERSION",
  "description": "Sub-1 MB live-hackable Janet Lisp agent harness (macOS binaries)",
  "license": "MIT",
  "bin": { "ontrop": "bin/ontrop.js" },
  "files": ["bin", "vendor", "src", "README.md", "LICENSE", "NOTICE"],
  "os": ["darwin"],
  "engines": { "node": ">=16" },
  "repository": { "type": "git", "url": "https://github.com/QiuYi111/ontrop" },
  "homepage": "https://github.com/QiuYi111/ontrop"
}
JSON

( cd "$PKG" && npm pack --pack-destination "$OUT" >/dev/null )
TGZ="$OUT/ontrop-$VERSION.tgz"
printf 'built %s (%s bytes)\n' "$TGZ" "$(wc -c < "$TGZ" | tr -d ' ')"
printf 'publish with: npm publish %s\n' "$TGZ"
