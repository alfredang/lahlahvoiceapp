// Drives the real app: loads the speech model, feeds a recording through the microphone, and checks the text.
// On Windows it also dictates into another app with the hotkey and checks that the words arrive there.
//   npm run e2e            the built app
//   npm run e2e -- <path to LahLah Voice.exe>    the installed app
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { _electron, chromium } from "playwright-core";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const exe = process.argv[2];
const shots = process.env.SHOTS ?? path.join(os.tmpdir(), "lahlah-voice-shots");
fs.mkdirSync(shots, { recursive: true });
// Keep the downloaded model between runs when asked to; otherwise start as a new user would.
const data = process.env.E2E_DATA ?? fs.mkdtempSync(path.join(os.tmpdir(), "lahlah-voice-e2e-"));
fs.rmSync(path.join(data, "lahlah-voice.json"), { force: true });

const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${what}`);
  if (!ok) failures.push(what);
};

const args = [
  ...(exe ? [] : [root]),
  "--no-sandbox", // or the simulated microphone cannot read the recording
  "--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream",
  `--use-file-for-fake-audio-capture=${path.join(root, "tests", "speech.wav")}`,
];
const env = { ...process.env, LAHLAH_VOICE_USER_DATA: data };
const errors = [];
const isMain = (w) => w.url().endsWith("index.html");
const waitFor = async (what, find) => {
  for (let i = 0; i < 300; i++) {
    const found = await find();
    if (found) return found;
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`${what} did not appear within a minute`);
};
let page, close;
if (exe) {
  // Start the installed app the way a person does and connect once it has loaded. Playwright's own Electron
  // launcher attaches while an installed app's windows are still loading, and hangs on Windows.
  const port = 9444;
  const running = spawn(exe, [...args, `--remote-debugging-port=${port}`], { env, stdio: "inherit" });
  await waitFor("The window", () =>
    fetch(`http://127.0.0.1:${port}/json/list`).then((r) => r.json()).then((all) => all.some((t) => t.url.endsWith("index.html")), () => false));
  await new Promise((r) => setTimeout(r, 3000));
  const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`);
  page = await waitFor("The page", () => browser.contexts().flatMap((c) => c.pages()).find(isMain));
  close = async () => running.kill();
} else {
  const app = await _electron.launch({ args, cwd: root, env });
  page = await waitFor("The window", () => app.windows().find(isMain));
  close = () => app.evaluate(({ app }) => app.exit(0));
}
page.on("pageerror", (e) => errors.push(String(e)));
page.on("console", (m) => (m.type() === "error" ? errors.push(m.text()) : console.log(`      ${m.text()}`)));

try {
  await page.getByRole("heading", { name: "Say what you mean, in any app" }).waitFor();
  await page.screenshot({ path: path.join(shots, "1-first-run.png") });
  let started = Date.now();
  await page.waitForFunction(() => ["ready", "failed"].includes(document.documentElement.dataset.speech), null, { timeout: 600_000 });
  check((await page.evaluate(() => document.documentElement.dataset.speech)) === "ready", `speech model ready in ${Math.round((Date.now() - started) / 1000)} s`);
  check(await page.evaluate(() => crossOriginIsolated), "speech can use several processor cores");

  // Dictate inside the window. The recording lasts about 6 seconds and says
  // "Um, the meeting is on Tuesday, no wait, Wednesday."
  await page.getByRole("button", { name: "Speak" }).click();
  await page.waitForTimeout(6500);
  await page.screenshot({ path: path.join(shots, "2-listening.png") });
  started = Date.now();
  await page.getByRole("button", { name: "Finish" }).click();
  const said = page.locator(".said").first();
  await said.waitFor({ timeout: 120_000 });
  const text = await said.textContent();
  console.log(`      heard: ${JSON.stringify(text)} in ${((Date.now() - started) / 1000).toFixed(1)} s`);
  check(/meeting is on Wednesday/i.test(text) && !/tuesday|\bum\b/i.test(text), "fillers and the spoken correction are handled");

  // Dictionary, settings and About.
  await page.getByRole("button", { name: "Dictionary" }).click();
  await page.getByLabel("Word or name").fill("Priya");
  await page.getByLabel("Heard as (optional)").fill("pria, preya");
  await page.getByRole("button", { name: "Add" }).click();
  check(await page.getByText("Heard as pria, preya").isVisible(), "a dictionary word is saved");
  await page.screenshot({ path: path.join(shots, "3-dictionary.png") });
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByLabel("Dictate").click();
  await page.keyboard.press("Control+Alt+KeyD");
  await page.getByLabel("Dictate").filter({ hasText: "D" }).waitFor();
  const saved = () => JSON.parse(fs.readFileSync(path.join(data, "lahlah-voice.json"), "utf8"));
  check(saved().settings.hotkey === "Control+Alt+D", "a new hotkey is saved");
  await page.screenshot({ path: path.join(shots, "4-settings.png") });
  await page.getByRole("button", { name: "About" }).click();
  await page.screenshot({ path: path.join(shots, "5-about.png") });
  check(await page.locator("p").filter({ hasText: /^Version \d/ }).isVisible(), "About shows the version");

  if (process.platform === "win32") {
    // A separate program with a text box, and the real hotkey sent through Windows.
    const out = path.join(data, "typed.txt");
    fs.rmSync(out, { force: true });
    const target = spawn("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "target.ps1"), out], { stdio: "inherit" });
    await page.waitForTimeout(6000);
    // Never block this process while the app records: Playwright pauses each new audio worklet until it answers,
    // so a blocked test means an empty recording.
    const press = (action) => new Promise((done) =>
      spawn("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "keys.ps1"), action], { stdio: "inherit" }).on("exit", done));
    const typed = () => (fs.existsSync(out) ? fs.readFileSync(out, "utf8").replace(/^\uFEFF/, "") : "");
    const arrives = async (count) => {
      for (let i = 0; i < 120; i++) {
        if ((typed().match(/Wednesday/gi) ?? []).length >= count) return true;
        await page.waitForTimeout(500);
      }
      return false;
    };
    const before = "kept by the clipboard check";
    const shell = (command) => execFileSync("powershell", ["-NoProfile", "-STA", "-Command", command], { encoding: "utf8" }).trim();
    shell(`Set-Clipboard -Value '${before}'`);
    await press("tap");
    await page.waitForTimeout(6500);
    execFileSync("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "screen.ps1"), path.join(shots, "6-listening-pill.png")], { stdio: "inherit" });
    await press("tap");
    check(await arrives(1), `tap to start and stop types into another app: ${JSON.stringify(typed())}`);
    await page.waitForTimeout(2500);
    check(shell("Get-Clipboard -Raw") === before, "the clipboard is given back");
    const pill = page.context().pages().find((w) => w.url().endsWith("hud.html"));
    const held = press("hold");
    await page.waitForTimeout(5000);
    const label = await pill.locator("#label").textContent();
    check(/Let go to finish/.test(label), `the pill knows the key is held: ${JSON.stringify(label)}`);
    await held;
    check(await arrives(2), `hold to talk types into another app: ${JSON.stringify(typed())}`);
    await page.waitForTimeout(1500);
    await press("last");
    check(await arrives(3), "paste last dictation works");
    target.kill();
  }
  check(!errors.length, `no errors in the window${errors.length ? `: ${errors.join(" | ")}` : ""}`);
} catch (error) {
  failures.push(String(error));
  console.error(error);
  await page.screenshot({ path: path.join(shots, "failure.png") }).catch(() => {});
} finally {
  await close().catch(() => {});
}
console.log(failures.length ? `\n${failures.length} FAILED` : "\nALL PASSED");
process.exit(failures.length ? 1 : 0);
