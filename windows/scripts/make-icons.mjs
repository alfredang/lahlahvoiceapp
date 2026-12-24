// Makes the Windows icons from the Mac app's 1024 px icon, so every platform shares one drawing.
// The results in resources/ are committed; run this only after scripts/make_icon.swift changes.
//   npm run icons        (macOS: uses sips)
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const master = path.join(root, "..", "Assets", "Mac.xcassets", "AppIcon.appiconset", "mac-1024.png");
const out = path.join(root, "resources");
// The Mac artwork keeps a wide margin. Windows icons fill the tile, so crop to the 824 px shape first.
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "lahlah-ico-"));
const tile = path.join(tmp, "tile.png");
execFileSync("sips", ["-c", "840", "840", master, "--out", tile], { stdio: "ignore" });
const png = (size, file) => execFileSync("sips", ["-z", String(size), String(size), tile, "--out", file], { stdio: "ignore" });

png(256, path.join(out, "icon.png"));

// .ico: a directory of PNG images (Windows Vista and later read these directly).
const sizes = [16, 24, 32, 48, 64, 128, 256];
const images = sizes.map((s) => {
  const f = path.join(tmp, `${s}.png`);
  png(s, f);
  return fs.readFileSync(f);
});
fs.rmSync(tmp, { recursive: true, force: true });
const header = Buffer.alloc(6 + 16 * sizes.length);
header.writeUInt16LE(1, 2);
header.writeUInt16LE(sizes.length, 4);
let offset = header.length;
sizes.forEach((s, i) => {
  const at = 6 + 16 * i;
  header.writeUInt8(s === 256 ? 0 : s, at);
  header.writeUInt8(s === 256 ? 0 : s, at + 1);
  header.writeUInt16LE(1, at + 4);
  header.writeUInt16LE(32, at + 6);
  header.writeUInt32LE(images[i].length, at + 8);
  header.writeUInt32LE(offset, at + 12);
  offset += images[i].length;
});
fs.writeFileSync(path.join(out, "icon.ico"), Buffer.concat([header, ...images]));
console.log("icons written to resources/");
