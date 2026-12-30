// Windows only. Proves that an installed app updates itself:
//   node tests/update.mjs "<path to the installed .exe>" <folder with a newer build>
// The newer build is offered from this computer instead of GitHub. Then the test presses "Restart to update" the way a
// person does, and waits for the newer program to be in place and running.
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { chromium } from "playwright-core";

const [exe, feed] = process.argv.slice(2);
const image = path.basename(exe), wait = (ms) => new Promise((r) => setTimeout(r, ms));
const newer = /^version: (\S+)/m.exec(fs.readFileSync(path.join(feed, "latest.yml"), "utf8"))[1];
const powershell = (command) => execFileSync("powershell", ["-NoProfile", "-Command", command], { encoding: "utf8" }).trim();
const installed = () => { try { return powershell(`(Get-Item '${exe}').VersionInfo.ProductVersion`); } catch { return ""; } };
const running = () => { try { return Number(powershell(`@(Get-Process | Where-Object { $_.Path -eq '${exe}' }).Count`)); } catch { return 0; } };
const until = async (what, seconds, check) => {
  for (const end = Date.now() + seconds * 1000; Date.now() < end; await wait(1000)) {
    const found = await check();
    if (found) return found;
  }
  throw new Error(`Timed out: ${what} (installed ${installed()}, ${running()} running)`);
};

const asked = [];
const server = http.createServer((request, response) => {
  const file = path.join(feed, path.basename(decodeURIComponent(new URL(request.url, "http://x").pathname)));
  asked.push(path.basename(file));
  if (!fs.existsSync(file)) return void response.writeHead(404).end();
  response.writeHead(200, { "content-length": fs.statSync(file).size });
  fs.createReadStream(file).pipe(response);
}).listen(8099, "127.0.0.1");

try {
  execFileSync("taskkill", ["/F", "/T", "/IM", image], { stdio: "ignore" });
  await wait(2000);
} catch { /* it was not running */ }
const config = path.join(path.dirname(exe), "resources", "app-update.yml");
const before = installed(), original = fs.readFileSync(config, "utf8");
console.log(`installed ${before}, reading updates from:\n${original}`);
if (!/provider: github/.test(original)) throw new Error("The installed app does not read its updates from GitHub");
fs.writeFileSync(config, `provider: generic\nurl: http://127.0.0.1:8099\n${/^updaterCacheDirName: .*$/m.exec(original)?.[0] ?? ""}\n`);

const port = 9555;
spawn(exe, [`--remote-debugging-port=${port}`], { detached: true, stdio: "ignore" }).unref();
await until("the window", 60, () => fetch(`http://127.0.0.1:${port}/json/list`).then((r) => r.json()).then((all) => all.some((t) => t.url.endsWith("index.html")), () => false));
await wait(3000);
const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`);
const page = await until("the page", 30, () => browser.contexts().flatMap((c) => c.pages()).find((p) => p.url().endsWith("index.html")));
const button = page.getByRole("button", { name: /^Restart to update/ }).first();
await button.waitFor({ timeout: 180_000 });
console.log(`ready to restart; the app asked for ${asked.join(", ")}`);
if (installed() !== before) throw new Error("The app replaced itself before the person pressed the button");
await button.click().catch((e) => { if (!/closed/i.test(String(e))) throw e; });
await until("the newer program", 180, () => installed().startsWith(newer));
await until("the app running again", 90, () => running() > 0);
console.log(`PASS  updated itself from ${before} to ${installed()} and started again`);
server.close();
process.exit(0);
