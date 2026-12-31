#!/usr/bin/env node
"use strict";

const { spawnSync } = require("node:child_process");

const PACKAGES = {
  "darwin-arm64": "@lndgalante/npmassacre-darwin-arm64",
  "linux-arm64": "@lndgalante/npmassacre-linux-arm64",
  "linux-x64": "@lndgalante/npmassacre-linux-x64",
};

const key = `${process.platform}-${process.arch}`;
const pkg = PACKAGES[key];

if (!pkg) {
  console.error(
    `npmassacre has no prebuilt binary for ${key} (supported: ${Object.keys(PACKAGES).join(", ")}).`
  );
  process.exit(1);
}

let bin;
try {
  bin = require.resolve(`${pkg}/bin/npmassacre`);
} catch {
  console.error(
    `npmassacre binary package ${pkg} is not installed. Reinstall without --omit=optional, or install via Homebrew: brew install lndgalante/tap/npmassacre`
  );
  process.exit(1);
}

const result = spawnSync(bin, process.argv.slice(2), { stdio: "inherit" });
if (result.error) {
  console.error(result.error.message);
  process.exit(1);
}
if (result.signal) {
  process.kill(process.pid, result.signal);
}
process.exit(result.status ?? 1);
