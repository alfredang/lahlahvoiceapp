// Drives the real app: loads the speech model, feeds a recording through the microphone, and checks the text.
// On Windows it also dictates into another app with the hotkey and checks that the words arrive there.
//   npm run e2e            the built app
//   npm run e2e -- <path to LahLah Voice.exe>    the installed app
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { _electron } from "playwright-core";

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
const app = await _electron.launch({ args, ...(exe ? { executablePath: exe } : { cwd: root }), env: { ...process.env, LAHLAH_VOICE_USER_DATA: data } });
const errors = [];
const mainWindow = async () => {
  for (;;) {
    const found = app.windows().find((w) => w.url().endsWith("index.html"));
    if (found) return found;
    await new Promise((r) => setTimeout(r, 200));
  }
};
const page = await mainWindow();
page.on("pageerror", (e) => errors.push(String(e)));
page.on("console", (m) => m.type() === "error" && errors.push(m.text()));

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
  check(await page.getByText(/^Version \d/).isVisible(), "About shows the version");

  if (process.platform === "win32") {
    // A separate program with a text box, and the real hotkey sent through Windows.
    const out = path.join(data, "typed.txt");
    fs.rmSync(out, { force: true });
    const target = spawn("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "target.ps1"), out], { stdio: "inherit" });
    await page.waitForTimeout(6000);
    const press = (action) => execFileSync("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "keys.ps1"), action], { stdio: "inherit" });
    const typed = () => (fs.existsSync(out) ? fs.readFileSync(out, "utf8").replace(/^\uFEFF/, "") : "");
    const arrives = async (count) => {
      for (let i = 0; i < 120; i++) {
        if ((typed().match(/Wednesday/gi) ?? []).length >= count) return true;
        await page.waitForTimeout(500);
      }
      return false;
    };
    const before = "kept by the clipboard check";
    await app.evaluate(({ clipboard }, value) => clipboard.writeText(value), before);
    press("tap");
    await page.waitForTimeout(6500);
    execFileSync("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path.join(root, "tests", "screen.ps1"), path.join(shots, "6-listening-pill.png")], { stdio: "inherit" });
    press("tap");
    check(await arrives(1), `tap to start and stop types into another app: ${JSON.stringify(typed())}`);
    await page.waitForTimeout(2500);
    check((await app.evaluate(({ clipboard }) => clipboard.readText())) === before, "the clipboard is given back");
    press("hold");
    check(await arrives(2), `hold to talk types into another app: ${JSON.stringify(typed())}`);
    await page.waitForTimeout(1500);
    press("last");
    check(await arrives(3), "paste last dictation works");
    target.kill();
  }
  check(!errors.length, `no errors in the window${errors.length ? `: ${errors.join(" | ")}` : ""}`);
} catch (error) {
  failures.push(String(error));
  console.error(error);
  await page.screenshot({ path: path.join(shots, "failure.png") }).catch(() => {});
} finally {
  await app.evaluate(({ app }) => app.exit(0)).catch(() => {});
}
console.log(failures.length ? `\n${failures.length} FAILED` : "\nALL PASSED");
process.exit(failures.length ? 1 : 0);
