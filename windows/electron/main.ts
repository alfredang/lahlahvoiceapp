// LahLah Voice for Windows (Electron main process).
//
// The main window holds the interface, the microphone and the speech worker. It is hidden rather than
// closed, so the hotkey works in any app. This process owns the hotkeys, the listening pill, pasting and
// saved data. Pages are served from app://lahlah/ (the built dist/ folder) and run sandboxed, reaching this
// process only through preload.ts.
import fs from "node:fs";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { BrowserWindow, ClipboardItem, Menu, Tray, app, clipboard, globalShortcut, ipcMain, nativeImage, protocol, screen, session, shell } from "electron";
import type { AppState, DictionaryEntry, HudState, Settings } from "../core/types";
import { foregroundWindow, isKeyDown, isWindows, keyCode, loadNative, maskAltTap, pressPaste, processOf } from "./native";
import { Store } from "./store";
import { createUpdates } from "./updates";

const NAME = "LahLah Voice";
const HOLD_MS = 350; // longer than this counts as holding the key to talk
const here = path.dirname(fileURLToPath(import.meta.url));
const dist = path.resolve(here, "..", "dist");
const preload = path.join(here, "preload.cjs");
const testing = !!process.env.LAHLAH_VOICE_USER_DATA;
const quiet = testing && !isWindows; // tests on a developer's Mac leave its hotkeys and focus alone

app.setName(NAME);
if (process.env.LAHLAH_VOICE_USER_DATA) app.setPath("userData", process.env.LAHLAH_VOICE_USER_DATA);
if (isWindows) app.setAppUserModelId("com.tertiaryinfotech.lahlahvoice.windows");
app.commandLine.appendSwitch("autoplay-policy", "no-user-gesture-required");

protocol.registerSchemesAsPrivileged([
  { scheme: "app", privileges: { standard: true, secure: true, supportFetchAPI: true, codeCache: true, corsEnabled: true } },
]);

let store: Store;
let win: BrowserWindow;
let hud: BrowserWindow;
let tray: Tray | null = null;
let quitting = false;
let hotkeyProblem: string | null = null;
const { updates, info: updateInfo } = createUpdates({
  auto: () => store.data.settings.autoUpdate,
  changed: (info) => { if (win && !win.isDestroyed()) win.webContents.send("update", info); },
});

type Phase = "idle" | "listening" | "writing";
let phase: Phase = "idle";
let target = 0n; // the window that was in front when dictation started
let keyHeld = false;
let hudTimer: NodeJS.Timeout | undefined;

// ---------- Pages ----------

const TYPES: Record<string, string> = {
  ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css",
  ".wasm": "application/wasm", ".png": "image/png",
};

function servePages() {
  protocol.handle("app", async (request) => {
    const file = path.normalize(path.join(dist, decodeURIComponent(new URL(request.url).pathname)));
    if (!file.startsWith(dist + path.sep)) return new Response("Not found", { status: 404 });
    try {
      return new Response(new Uint8Array(await fs.promises.readFile(file)), {
        headers: {
          "content-type": TYPES[path.extname(file)] ?? "application/octet-stream",
          // Lets the speech engine use several processor cores.
          "cross-origin-opener-policy": "same-origin",
          "cross-origin-embedder-policy": "credentialless",
          "cross-origin-resource-policy": "same-origin",
        },
      });
    } catch {
      return new Response("Not found", { status: 404 });
    }
  });
}

function lockDown(w: BrowserWindow) {
  w.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https:\/\//i.test(url)) void shell.openExternal(url);
    return { action: "deny" };
  });
  w.webContents.on("will-navigate", (event, url) => {
    if (!url.startsWith("app://lahlah/")) event.preventDefault();
  });
}

const webPreferences = { preload, contextIsolation: true, nodeIntegration: false, sandbox: true, spellcheck: false, backgroundThrottling: false };

function createWindows() {
  win = new BrowserWindow({
    width: 980, height: 700, minWidth: 760, minHeight: 560, show: false, title: NAME, backgroundColor: "#f3f1eb",
    icon: path.join(here, "icon.png"), autoHideMenuBar: true, webPreferences,
  });
  lockDown(win);
  win.on("close", (event) => {
    if (quitting) return;
    event.preventDefault(); // keep listening for the hotkey from the notification area
    win.hide();
  });
  win.once("ready-to-show", () => {
    if (quiet) win.showInactive();
    else if (!process.argv.includes("--hidden")) win.show();
  });
  void win.loadURL("app://lahlah/index.html");

  hud = new BrowserWindow({
    width: 340, height: 64, show: false, frame: false, transparent: true, resizable: false, movable: false, focusable: false,
    skipTaskbar: true, alwaysOnTop: true, hasShadow: false, webPreferences,
  });
  hud.setAlwaysOnTop(true, "screen-saver");
  hud.setIgnoreMouseEvents(true);
  lockDown(hud);
  void hud.loadURL("app://lahlah/hud.html");
}

function showWindow() {
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
}

function setHud(state: HudState) {
  clearTimeout(hudTimer);
  hud.webContents.send("hud", state);
  if (state.kind === "hidden") return hud.hide();
  if (!hud.isVisible()) {
    const { workArea } = screen.getDisplayNearestPoint(screen.getCursorScreenPoint());
    const [width, height] = hud.getSize();
    hud.setPosition(Math.round(workArea.x + (workArea.width - width) / 2), workArea.y + workArea.height - height - 24);
    hud.showInactive();
  }
  if (state.kind === "message") hudTimer = setTimeout(() => setHud({ kind: "hidden" }), 3500);
}

// ---------- Dictation ----------

function start(held: boolean) {
  if (phase !== "idle") return;
  phase = "listening";
  target = foregroundWindow();
  setHud({ kind: "starting" });
  if (!quiet) globalShortcut.register("Escape", cancel);
  win.webContents.send("record", { action: "start", held });
}

function stop() {
  if (phase !== "listening") return;
  phase = "writing";
  globalShortcut.unregister("Escape");
  setHud({ kind: "writing" });
  win.webContents.send("record", { action: "stop" });
}

function cancel() {
  if (phase === "idle") return;
  phase = "idle";
  globalShortcut.unregister("Escape");
  win.webContents.send("record", { action: "cancel" });
  setHud({ kind: "hidden" });
}

function finishWith(message: string | null) {
  phase = "idle";
  globalShortcut.unregister("Escape");
  setHud(message ? { kind: "message", text: message } : { kind: "hidden" });
}

/** Tap to start and tap to stop, or hold to talk and let go to stop. */
function onHotkey() {
  if (keyHeld) return; // Windows repeats a held key
  maskAltTap();
  if (phase === "listening") return stop();
  if (phase === "writing") return;
  const key = keyCode(store.data.settings.hotkey);
  const pressed = Date.now();
  start(false);
  if (!isWindows || !key) return;
  keyHeld = true;
  const poll = setInterval(() => {
    if (isKeyDown(key)) return;
    clearInterval(poll);
    keyHeld = false;
    if (Date.now() - pressed > HOLD_MS) stop();
  }, 25);
}

/** What's on the clipboard now, read in full so it can be put back after a paste. */
async function saveClipboard(): Promise<ClipboardItem | null> {
  try {
    const [item] = await clipboard.read();
    const kept: Record<string, Blob> = {};
    for (const type of ["text/plain", "text/html", "text/rtf", "image/png"]) {
      if (item?.types.includes(type)) kept[type] = (await item.getType(type)) as Blob;
    }
    return Object.keys(kept).length ? new ClipboardItem(kept) : null;
  } catch {
    return null; // copied files and other formats can't be put back
  }
}

/** Pastes into the app that was in front. Returns a message if the person has to do something. */
async function insert(text: string): Promise<string | null> {
  if (win.isFocused()) return null; // speaking into LahLah Voice itself: the text is listed there
  if (!isWindows) return "Dictation saved.";
  if (!target || processOf(target) === process.pid) {
    await clipboard.writeText(text);
    return "Copied. Press Ctrl+V to paste.";
  }
  const before = await saveClipboard();
  await clipboard.writeText(text);
  if (!(await pressPaste(target))) return "Couldn't paste there. Press Ctrl+V to paste.";
  setTimeout(async () => {
    // Give back what was there, unless something newer has replaced the dictation.
    if (before && (await clipboard.readText()) === text) await clipboard.write([before]);
  }, 1200);
  return null;
}

async function pasteLast() {
  const last = store.data.history[0];
  if (phase !== "idle") return;
  if (!last) return setHud({ kind: "message", text: "No dictation to paste yet." });
  maskAltTap();
  target = foregroundWindow();
  const problem = await insert(last.text);
  if (problem) setHud({ kind: "message", text: problem });
}

// ---------- Hotkeys ----------

function registerHotkeys() {
  if (quiet) return;
  globalShortcut.unregisterAll();
  const { hotkey, pasteLastHotkey } = store.data.settings;
  const failed: string[] = [];
  const tryRegister = (accelerator: string, action: () => void) => {
    try {
      if (globalShortcut.register(accelerator, action)) return;
    } catch {
      /* not a valid accelerator */
    }
    failed.push(accelerator);
  };
  tryRegister(hotkey, onHotkey);
  if (pasteLastHotkey && pasteLastHotkey !== hotkey) tryRegister(pasteLastHotkey, () => void pasteLast());
  hotkeyProblem = failed.length ? `Another app is already using ${failed.join(" and ")}. Choose a different hotkey in Settings.` : null;
}

// ---------- Calls from the window (preload.ts) ----------

const state = (): AppState => ({ ...store.data, version: app.getVersion(), platform: process.platform, hotkeyProblem });

function registerIpc() {
  const handle = (channel: string, action: (value: any) => unknown) =>
    ipcMain.handle(channel, (event, value) => {
      if (event.sender !== win.webContents) throw new Error("Not allowed");
      return action(value);
    });

  handle("state", () => state());
  handle("settings", (patch: Partial<Settings>) => {
    const old = store.data.settings;
    const next = { ...old, ...patch };
    store.data.settings = next;
    store.save();
    if (next.hotkey !== old.hotkey || next.pasteLastHotkey !== old.pasteLastHotkey) registerHotkeys();
    if (next.startWithWindows !== old.startWithWindows && isWindows && !testing) {
      app.setLoginItemSettings({ openAtLogin: next.startWithWindows, args: ["--hidden"] });
    }
    if (next.autoUpdate !== old.autoUpdate) updates.autoChanged();
    return state();
  });
  handle("update:state", () => updateInfo());
  handle("update:check", () => updates.check().then(updateInfo));
  handle("update:download", () => updates.download().then(updateInfo));
  handle("update:install", () => updates.install());
  handle("dictionary", (entries: DictionaryEntry[]) => {
    store.data.dictionary = entries.map((e) => ({ term: String(e.term), soundsLike: e.soundsLike.map(String) }));
    store.save();
    return state();
  });
  handle("history:delete", (id: string | null) => {
    store.data.history = id ? store.data.history.filter((h) => h.id !== id) : [];
    store.save();
    return state();
  });
  handle("hotkeys:pause", (paused: boolean) => (paused ? globalShortcut.unregisterAll() : registerHotkeys()));
  handle("toggle", () => (phase === "listening" ? stop() : start(false)));
  handle("copy", (text: string) => clipboard.writeText(String(text)));
  handle("level", (level: number) => {
    if (phase === "listening") setHud({ kind: "listening", level, held: keyHeld });
  });
  handle("problem", (message: string) => finishWith(message));
  handle("result", async ({ raw, text }: { raw: string; text: string }) => {
    if (phase !== "writing") return state(); // cancelled while writing
    if (!text) {
      finishWith("Didn't catch that. Try again.");
      return state();
    }
    store.addHistory({ id: randomUUID(), date: Date.now(), raw, text });
    finishWith(await insert(text));
    return state();
  });
}

// ---------- Start ----------

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on("second-instance", showWindow);
  app.on("before-quit", () => (quitting = true));
  app.on("activate", showWindow);
  app.on("will-quit", () => globalShortcut.unregisterAll());
  app.on("window-all-closed", () => app.quit());

  void app.whenReady().then(() => {
    loadNative(here);
    store = new Store(app.getPath("userData"));
    servePages();
    // The microphone is the only permission, and only for this app's own pages.
    session.defaultSession.setPermissionRequestHandler((contents, permission, allow) =>
      allow(permission === "media" && contents.getURL().startsWith("app://lahlah/")));
    session.defaultSession.setPermissionCheckHandler((_c, permission, origin) => permission === "media" && origin.startsWith("app://lahlah"));
    registerIpc();
    Menu.setApplicationMenu(isWindows ? null : Menu.buildFromTemplate([{ role: "appMenu" }, { role: "editMenu" }]));
    createWindows();
    registerHotkeys();
    updates.start();

    tray = new Tray(nativeImage.createFromPath(path.join(here, "icon.png")).resize({ width: 16, height: 16 }));
    tray.setToolTip(NAME);
    tray.on("click", showWindow);
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: "Open LahLah Voice", click: showWindow },
      { type: "separator" },
      { label: "Quit", click: () => { quitting = true; app.quit(); } },
    ]));
  });
}
