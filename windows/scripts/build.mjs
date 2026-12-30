// Bundles the pages into dist/ and the Electron main process into app-dist/. electron-builder packs both.
import { build } from "esbuild";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const at = (...parts) => path.join(root, ...parts);
for (const folder of ["dist", "app-dist"]) {
  fs.rmSync(at(folder), { recursive: true, force: true });
  fs.mkdirSync(at(folder), { recursive: true });
}

const common = { bundle: true, legalComments: "none", logLevel: "warning", minify: true };
await build({
  ...common, platform: "browser", target: "chrome140", format: "esm", outdir: at("dist"),
  entryPoints: { app: at("src/app.ts"), hud: at("src/hud.ts"), "speech.worker": at("src/speech.worker.ts") },
  conditions: ["browser", "import"],
  // The plain processor build of the speech engine: smaller, and the same on every PC.
  alias: { "onnxruntime-web/webgpu": "onnxruntime-web/wasm" },
});
// electron-updater still calls require(); an ESM file gets one made for it.
const banner = { js: 'import { createRequire as __createRequire } from "node:module"; const require = __createRequire(import.meta.url);' };
await build({ ...common, banner, platform: "node", target: "node22", format: "esm", external: ["electron"], entryPoints: [at("electron/main.ts")], outfile: at("app-dist/main.mjs") });
await build({ ...common, platform: "node", target: "node22", format: "cjs", external: ["electron"], entryPoints: [at("electron/preload.ts")], outfile: at("app-dist/preload.cjs") });

for (const f of ["index.html", "hud.html", "styles.css", "hud.css", "recorder.worklet.js"]) fs.copyFileSync(at("src", f), at("dist", f));
fs.copyFileSync(at("resources/icon.png"), at("dist/icon.png"));
fs.copyFileSync(at("resources/icon.png"), at("app-dist/icon.png"));
fs.mkdirSync(at("dist/ort"));
for (const f of ["ort-wasm-simd-threaded.mjs", "ort-wasm-simd-threaded.wasm"]) fs.copyFileSync(at("node_modules/onnxruntime-web/dist", f), at("dist/ort", f));

// The keyboard and window calls use koffi's prebuilt Windows binary. npm skips it when building on a Mac, so
// fetch the exact version in package-lock.json and check it against the recorded hash.
const name = "@koromix/koffi-win32-x64";
const { version, integrity } = JSON.parse(fs.readFileSync(at("package-lock.json"), "utf8")).packages[`node_modules/${name}`];
const native = at("vendor", `koffi-win32-x64-${version}.node`);
if (!fs.existsSync(native)) {
  const response = await fetch(`https://registry.npmjs.org/${name}/-/koffi-win32-x64-${version}.tgz`);
  if (!response.ok) throw new Error(`Could not download ${name}: ${response.status}`);
  const tarball = Buffer.from(await response.arrayBuffer());
  const [algorithm, expected] = [integrity.slice(0, integrity.indexOf("-")), integrity.slice(integrity.indexOf("-") + 1)];
  if (createHash(algorithm).update(tarball).digest("base64") !== expected) throw new Error(`${name} does not match package-lock.json`);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "lahlah-koffi-"));
  fs.writeFileSync(path.join(tmp, "package.tgz"), tarball);
  execFileSync("tar", ["-xzf", "package.tgz"], { cwd: tmp });
  fs.mkdirSync(at("vendor"), { recursive: true });
  fs.copyFileSync(path.join(tmp, "package", "win32_x64", "koffi.node"), native);
  fs.rmSync(tmp, { recursive: true, force: true });
}
fs.copyFileSync(native, at("app-dist/koffi.node"));
console.log("built dist/ and app-dist/");
