#!/usr/bin/env node
// One version for every Aplyna SDK package.
//
//   node scripts/version.mjs current          print the version releases use
//   node scripts/version.mjs check [version]  fail unless every place agrees
//   node scripts/version.mjs set <version>    write the version everywhere
//
// Releases are cut from the public repository when this version has no git tag
// yet (see .github/workflows/release.yml there), so `set` is the release switch.
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const semver = /^\d+\.\d+\.\d+$/;

// Manifests: [file, pattern whose first group is the version].
const manifests = [
  ["react-native/package.json", /^ {2}"version": "([^"]+)"/m],
  ["flutter/pubspec.yaml", /^version: (\S+)$/m],
  ["flutter/ios/aplyna.podspec", /s\.version\s*=\s*'([^']+)'/],
  ["flutter/android/build.gradle", /^version = '([^']+)'/m],
  ["android/build.gradle.kts", /^version = "([^"]+)"/m],
];
const lockFile = "react-native/package-lock.json";
const changelog = "flutter/CHANGELOG.md";
// The version each native core reports with its events.
const reported = /("sdk_version"\s*[:,]\s*")([^"]+)(")/g;
const sourceRoots = [
  "ios/Sources",
  "android/src/main",
  "react-native/ios",
  "react-native/android/src/main",
  "flutter/ios/Classes",
  "flutter/android/src/main",
];

const read = (file) => readFileSync(join(root, file), "utf8");
const write = (file, text) => writeFileSync(join(root, file), text);

function sources(directory) {
  const path = join(root, directory);
  if (!existsSync(path)) return [];
  return readdirSync(path, { withFileTypes: true, recursive: true })
    .filter((entry) => entry.isFile() && /\.(swift|kt)$/.test(entry.name))
    .map((entry) => relative(root, join(entry.parentPath, entry.name)));
}

/** Every place a version is written, as [label, version]. */
function found() {
  const places = [];
  for (const [file, pattern] of manifests) {
    const match = pattern.exec(read(file));
    places.push([file, match ? match[1] : "(missing)"]);
  }
  const lock = JSON.parse(read(lockFile));
  places.push([lockFile, lock.version]);
  places.push([`${lockFile} packages[""]`, lock.packages?.[""]?.version]);
  for (const file of sourceRoots.flatMap(sources))
    for (const match of read(file).matchAll(reported))
      places.push([`${file} sdk_version`, match[2]]);
  return places;
}

function current() {
  const match = manifests[0][1].exec(read(manifests[0][0]));
  if (!match) throw Error(`No version in ${manifests[0][0]}`);
  return match[1];
}

function check(expected = current()) {
  const problems = found()
    .filter(([, version]) => version !== expected)
    .map(([place, version]) => `  ${place}: ${version} (expected ${expected})`);
  if (!new RegExp(`^## ${expected.replace(/\./g, "\\.")}\\s*$`, "m").test(read(changelog)))
    problems.push(`  ${changelog}: add a "## ${expected}" entry describing the release`);
  if (problems.length) {
    console.error(`SDK version ${expected} is not consistent:\n${problems.join("\n")}`);
    console.error(`Fix with: node scripts/version.mjs set ${expected}`);
    process.exit(1);
  }
  console.log(`All SDK versions are ${expected}.`);
}

function set(version) {
  if (!semver.test(version)) throw Error(`Use a plain version such as 1.2.3, not "${version}"`);
  for (const [file, pattern] of manifests) {
    const text = read(file);
    if (!pattern.test(text)) throw Error(`No version found in ${file}`);
    write(file, text.replace(pattern, (whole, old) => whole.replace(old, version)));
  }
  const lock = JSON.parse(read(lockFile));
  lock.version = version;
  if (lock.packages?.[""]) lock.packages[""].version = version;
  write(lockFile, JSON.stringify(lock, null, 2) + "\n");
  for (const file of sourceRoots.flatMap(sources)) {
    const text = read(file);
    const next = text.replace(reported, (_, before, __, after) => before + version + after);
    if (next !== text) write(file, next);
  }
  console.log(`Set every SDK version to ${version}.`);
  if (!read(changelog).includes(`## ${version}`))
    console.log(`Add a "## ${version}" entry to ${changelog} before releasing.`);
}

const [command, value] = process.argv.slice(2);
if (command === "current") console.log(current());
else if (command === "check") {
  if (value !== undefined && !semver.test(value)) {
    console.error(`"${value}" is not a release version (expected 1.2.3).`);
    process.exit(1);
  }
  check(value);
} else if (command === "set" && value) set(value);
else {
  console.error("Usage: node scripts/version.mjs current | check [version] | set <version>");
  process.exit(2);
}
