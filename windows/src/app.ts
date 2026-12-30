// The main window: the interface, plus the microphone and speech worker that every dictation uses.
import type { Api } from "../electron/preload";
import { finish, peakLevel, stripSoundNotes } from "../core/pipeline";
import { DOWNLOAD_PAGE, updateText, type UpdateInfo } from "../core/appUpdate";
import { LANGUAGES, MODELS, type AppState, type ModelId, type Settings } from "../core/types";
import { Recorder } from "./recorder";
import type { FromWorker, ToWorker } from "./speech.worker";

const lahlah = (window as unknown as { lahlah: Api }).lahlah;
const page = document.getElementById("page")!;
const SILENCE = 0.006;

let state: AppState;
let update: UpdateInfo;
let current = "home";
let recording = false;
let speech: { model: ModelId; status: "loading" | "ready" | "failed"; loaded: number; total: number; message?: string };

// ---------- Small helpers ----------

type Child = Node | string | null;
function el<K extends keyof HTMLElementTagNameMap>(tag: K, props: Record<string, unknown> = {}, ...children: Child[]) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key.startsWith("on")) node.addEventListener(key.slice(2), value as EventListener);
    else if (key.startsWith("aria-") || key === "for") node.setAttribute(key, String(value));
    else (node as any)[key] = value;
  }
  node.append(...children.filter((c): c is Node | string => c !== null));
  return node;
}

const HOTKEY_NAMES: Record<string, string> = { CommandOrControl: "Ctrl", Control: "Ctrl", Super: "Win" };
const keys = (accelerator: string) =>
  accelerator.split("+").flatMap((k, i) => [i ? " + " : "", el("kbd", {}, HOTKEY_NAMES[k] ?? k)]);

// ---------- Speech ----------

const worker = new Worker("speech.worker.js", { type: "module" });
const send = (message: ToWorker, transfer: Transferable[] = []) => worker.postMessage(message, transfer);
let job = 0;
const waiting = new Map<number, { resolve(text: string): void; reject(error: Error): void }>();

function loadModel(model: ModelId) {
  speech = { model, status: "loading", loaded: 0, total: 0 };
  send({ type: "load", model });
}

worker.onmessage = ({ data }: MessageEvent<FromWorker>) => {
  if (data.type === "text" || data.type === "error") {
    const entry = waiting.get(data.id);
    waiting.delete(data.id);
    if (data.type === "text") entry?.resolve(data.text);
    else entry?.reject(new Error(data.message));
    return;
  }
  if (data.model !== speech.model) return;
  if (data.type === "progress") Object.assign(speech, { loaded: data.loaded, total: data.total });
  else if (data.type === "ready") speech.status = "ready";
  else Object.assign(speech, { status: "failed", message: data.message });
  document.documentElement.dataset.speech = speech.status;
  drawSpeech();
};
worker.onerror = (event) => {
  Object.assign(speech, { status: "failed", message: event.message || "The speech engine didn't start." });
  document.documentElement.dataset.speech = "failed";
  drawSpeech();
};

function transcribe(audio: Float32Array): Promise<string> {
  const id = ++job;
  return new Promise((resolve, reject) => {
    waiting.set(id, { resolve, reject });
    send({ type: "transcribe", id, model: state.settings.model, language: state.settings.language, audio }, [audio.buffer as ArrayBuffer]);
  });
}

// ---------- Dictation ----------

const recorder = new Recorder();
let starting: Promise<void> = Promise.resolve();
let session = 0;

async function begin() {
  const mine = ++session;
  if (speech.status !== "ready") {
    await lahlah.problem(speech.status === "failed" ? "Open LahLah Voice: speech isn't set up." : "Still setting up speech. Try again soon.");
    if (speech.status === "failed") loadModel(state.settings.model);
    return;
  }
  setRecording(true);
  starting = recorder.start((level) => void lahlah.level(level));
  try {
    await starting;
    if (mine !== session) await recorder.stop();
  } catch (error: any) {
    await recorder.stop();
    if (mine !== session) return;
    session++;
    setRecording(false);
    await lahlah.problem(error?.name === "NotFoundError" ? "No microphone found." : "Allow the microphone in Windows Settings.");
  }
}

async function end(keep: boolean) {
  if (!recording) return;
  const mine = keep ? session : ++session;
  setRecording(false);
  await starting.catch(() => {});
  if (mine !== session) return;
  const audio = await recorder.stop();
  if (!keep) return;
  try {
    console.info(`recorded ${(audio.length / 16000).toFixed(1)} s, level ${peakLevel(audio).toFixed(3)}`);
    // Under a third of a second, or silence: there is nothing to write.
    const heard = audio.length > 16000 / 3 && peakLevel(audio) > SILENCE;
    const raw = heard ? stripSoundNotes(await transcribe(audio)) : "";
    if (mine !== session) return;
    state = await lahlah.result(raw, finish(raw, state.settings, state.dictionary));
    if (current === "home") draw();
  } catch (error) {
    console.error("Dictation failed:", error);
    await lahlah.problem("Something went wrong. Please try again.");
  }
}

function setRecording(on: boolean) {
  recording = on;
  const button = document.getElementById("speak");
  if (!button) return;
  button.textContent = on ? "Finish" : "Speak";
  button.classList.toggle("on", on);
}

lahlah.onRecord(({ action }) => void (action === "start" ? begin() : end(action === "stop")));

// ---------- Pages ----------

async function save(patch: Partial<Settings>) {
  state = await lahlah.saveSettings(patch);
  draw();
}

function drawSpeech() {
  const box = document.getElementById("speech");
  if (!box) return;
  const mb = (n: number) => Math.round(n / 1e6);
  box.hidden = speech.status === "ready";
  if (speech.status === "failed") {
    box.replaceChildren(
      el("h2", {}, "Speech isn't set up yet"),
      el("p", {}, "LahLah Voice couldn't get its speech model. Check your internet connection, then try again."),
      el("button", { className: "primary", onclick: () => { loadModel(state.settings.model); drawSpeech(); } }, "Try again"));
  } else if (speech.status === "loading") {
    const bar = el("progress", { "aria-label": "Speech model download" });
    if (speech.total) Object.assign(bar, { max: speech.total, value: speech.loaded });
    box.replaceChildren(
      el("h2", {}, "Getting speech ready"),
      el("p", { className: "muted" }, speech.total
        ? `${mb(speech.loaded)} of ${mb(speech.total)} MB. This download happens once, then dictation works offline.`
        : "This can take a moment."),
      bar);
  }
}

function home(): Child[] {
  const { settings, history, hotkeyProblem } = state;
  const nodes: Child[] = [
    el("h1", {}, "Say what you mean, in any app"),
    el("p", { className: "muted" }, "Hold ", ...keys(settings.hotkey), " and speak, then let go. Or tap it to start and tap again to finish. Your words appear where you're typing."),
    hotkeyProblem ? el("div", { className: "card warning", role: "alert" }, hotkeyProblem) : null,
    el("div", { className: "card", id: "speech", hidden: true }),
    el("div", { className: "card row" },
      el("div", {}, el("strong", {}, "Try it here"), el("div", { className: "muted" }, "What you say shows up below, ready to copy.")),
      el("button", { className: "primary", id: "speak", onclick: () => void lahlah.toggle() }, "Speak")),
  ];
  const list = el("div", { className: "card" },
    el("div", { className: "row" }, el("h2", {}, "Recent"),
      history.length ? el("button", { className: "plain small", onclick: async () => { if (confirm("Delete all your recent dictations?")) { state = await lahlah.deleteHistory(null); draw(); } } }, "Clear all") : null));
  if (!history.length) list.append(el("p", { className: "muted" }, settings.keepHistory ? "Your dictations will be listed here. They stay on this PC." : "History is turned off in Settings."));
  for (const item of history.slice(0, 50)) {
    const copy = el("button", { className: "plain small", onclick: () => { void lahlah.copy(item.text); copy.textContent = "Copied"; setTimeout(() => (copy.textContent = "Copy"), 1500); } }, "Copy");
    list.append(el("article", { className: "item" }, el("p", { className: "said" }, item.text),
      el("footer", {}, el("span", {}, new Date(item.date).toLocaleString([], { dateStyle: "medium", timeStyle: "short" })), copy,
        el("button", { className: "plain small", onclick: async () => { state = await lahlah.deleteHistory(item.id); draw(); } }, "Delete"))));
  }
  return [...nodes, list];
}

function dictionary(): Child[] {
  const term = el("input", { type: "text", id: "term", required: true, maxLength: 80 });
  const heard = el("input", { type: "text", id: "heard", maxLength: 200, placeholder: "lala voice, la la voice" });
  const form = el("form", { className: "add", onsubmit: async (event: Event) => {
    event.preventDefault();
    const value = term.value.trim();
    if (!value) return;
    const soundsLike = heard.value.split(",").map((s) => s.trim()).filter(Boolean);
    const others = state.dictionary.filter((e) => e.term.toLowerCase() !== value.toLowerCase());
    state = await lahlah.saveDictionary([{ term: value, soundsLike }, ...others]);
    draw();
    document.getElementById("term")?.focus();
  } }, el("label", {}, "Word or name", term), el("label", {}, "Heard as (optional)", heard), el("button", { className: "primary" }, "Add"));
  const list = el("div", { className: "card" }, el("h2", {}, "Your words"));
  if (!state.dictionary.length) list.append(el("p", { className: "muted" }, "Nothing here yet."));
  for (const entry of state.dictionary) {
    list.append(el("div", { className: "item row" },
      el("div", {}, el("strong", {}, entry.term), entry.soundsLike.length ? el("div", { className: "muted" }, `Heard as ${entry.soundsLike.join(", ")}`) : null),
      el("button", { className: "plain small", "aria-label": `Remove ${entry.term}`, onclick: async () => { state = await lahlah.saveDictionary(state.dictionary.filter((e) => e !== entry)); draw(); } }, "Remove")));
  }
  return [el("h1", {}, "Dictionary"), el("p", { className: "muted" }, "Names and terms you want spelled your way."), el("div", { className: "card" }, form), list];
}

function field(title: string, note: string, control: HTMLElement) {
  control.setAttribute("aria-label", title);
  return el("div", { className: "field row" }, el("div", {}, el("strong", {}, title), el("small", {}, note)), control);
}

function select(options: [string, string][], value: string, change: (value: string) => void) {
  const node = el("select", { onchange: () => change(node.value) });
  for (const [v, title] of options) node.append(el("option", { value: v, selected: v === value }, title));
  return node;
}

/** Click, then press the new combination. */
function hotkeyButton(setting: "hotkey" | "pasteLastHotkey") {
  const button = el("button", { className: "plain" }, ...keys(state.settings[setting]));
  button.onclick = async () => {
    await lahlah.pauseHotkeys(true);
    button.textContent = "Press the keys…";
    const done = async (accelerator: string | null) => {
      removeEventListener("keydown", listen, true);
      button.removeEventListener("blur", leave);
      await lahlah.pauseHotkeys(false);
      await save(accelerator ? { [setting]: accelerator } : {});
    };
    const leave = () => void done(null);
    const listen = (event: KeyboardEvent) => {
      event.preventDefault();
      event.stopPropagation();
      if (event.key === "Escape") return void done(null);
      const key = /^Key([A-Z])$/.exec(event.code)?.[1] ?? /^Digit(\d)$/.exec(event.code)?.[1] ??
        (/^(F\d{1,2}|Space|Insert|Home|End|PageUp|PageDown)$/.test(event.code) ? event.code : null);
      if (!key) return; // still holding only Ctrl, Alt or Shift
      const modifiers = [event.ctrlKey && "Control", event.altKey && "Alt", event.shiftKey && "Shift"].filter(Boolean);
      const alone = /^F\d/.test(key);
      if (!alone && !modifiers.some((m) => m !== "Shift")) {
        button.textContent = "Add Ctrl or Alt…";
        return;
      }
      void done([...modifiers, key].join("+"));
    };
    addEventListener("keydown", listen, true);
    button.addEventListener("blur", leave);
  };
  return button;
}

function settings(): Child[] {
  const s = state.settings;
  const check = (key: "keepHistory" | "startWithWindows" | "autoUpdate") =>
    el("input", { type: "checkbox", checked: s[key], onchange: (e: Event) => void save({ [key]: (e.target as HTMLInputElement).checked }) });
  return [
    el("h1", {}, "Settings"),
    state.hotkeyProblem ? el("div", { className: "card warning", role: "alert" }, state.hotkeyProblem) : null,
    el("div", { className: "card" }, el("h2", {}, "Hotkeys"),
      field("Dictate", "Hold to talk, or tap to start and stop.", hotkeyButton("hotkey")),
      field("Paste last dictation", "Puts your last dictation in again.", hotkeyButton("pasteLastHotkey"))),
    el("div", { className: "card" }, el("h2", {}, "Speech"),
      field("Language", "The language you speak.", select(LANGUAGES, s.language, (v) => void save({ language: v }))),
      field("Speech model", MODELS[s.model].note + " Downloaded once.", select(Object.entries(MODELS).map(([id, m]) => [id, m.title]), s.model, (v) => { loadModel(v as ModelId); void save({ model: v as ModelId }); })),
      el("div", { id: "speech", hidden: true })),
    el("div", { className: "card" }, el("h2", {}, "Writing"),
      field("Style", "Fillers and spoken corrections are tidied in both.", select([["natural", "Natural"], ["veryCasual", "Very casual, lowercase"]], s.style, (v) => void save({ style: v as Settings["style"] })))),
    el("div", { className: "card" }, el("h2", {}, "General"),
      field("Keep recent dictations", "Saved on this PC only.", check("keepHistory")),
      field("Start with Windows", "Ready in the notification area when you sign in.", check("startWithWindows"))),
    el("div", { className: "card" }, el("h2", {}, "Updates"),
      field("Update LahLah Voice automatically", "A newer version is downloaded in the background and installed when you quit, or at once with Restart to update.", check("autoUpdate")),
      el("div", { id: "update", className: "field row" })),
  ];
}

/** The version under the menu, and Settings › Updates. Drawn on its own, so a download never disturbs what someone is doing. */
function drawUpdate() {
  const { status } = update;
  const restart = () => el("button", { className: "primary", onclick: () => void lahlah.update.install() }, "Restart to update");
  document.getElementById("version")!.replaceChildren(
    ...(status === "ready" ? [el("span", {}, `New version ${update.version} is available.`), restart()] : []), el("span", {}, `Version ${state.version} for Windows`));
  const box = document.getElementById("update");
  if (!box) return;
  const action = status === "ready" ? restart()
    : status === "available" ? el("button", { className: "primary", onclick: () => void lahlah.update.download() }, "Download and install")
    : status === "unsupported" ? null
    : el("button", { className: "plain", disabled: status === "checking" || status === "downloading", onclick: () => void lahlah.update.check() }, "Check for updates");
  const words = el("div", { role: "status" }, updateText(update) || `Version ${state.version}`,
    status === "error" ? el("div", {}, el("a", { href: DOWNLOAD_PAGE, target: "_blank", rel: "noopener" }, "Open the download page")) : null);
  box.replaceChildren(words, ...(action ? [action] : []));
}
lahlah.update.onChange((info) => { update = info; if (state) drawUpdate(); });

function about(): Child[] {
  const link = (text: string, href: string) => el("p", {}, el("a", { href, target: "_blank", rel: "noopener" }, text));
  return [
    el("h1", {}, "About"),
    el("div", { className: "card" }, el("h2", {}, "LahLah Voice for Windows"),
      el("p", {}, "Removes the ums, follows your corrections and writes what you intended."),
      el("p", { className: "muted" }, `Version ${state.version}`)),
    el("div", { className: "card" }, el("h2", {}, "Your privacy"),
      el("p", {}, "No account, no servers, no tracking. Your voice and text stay on this PC. The speech model is downloaded once from Hugging Face."),
      link("Privacy policy", "https://www.tertiaryinfotech.com/privacy"), link("Terms of service", "https://www.tertiaryinfotech.com/terms")),
    el("div", { className: "card" }, el("h2", {}, "Developer"), el("p", {}, "Tertiary Infotech Academy Pte Ltd"),
      link("tertiaryinfotech.com", "https://www.tertiaryinfotech.com"), link("Support", "https://alfredang.github.io/lahlahvoiceapp/support.html")),
  ];
}

const PAGES: Record<string, () => Child[]> = { home, dictionary, settings, about };

function draw() {
  page.replaceChildren(...PAGES[current]().filter((n): n is Node => n !== null));
  document.querySelectorAll<HTMLElement>("nav button").forEach((b) => {
    if (b.dataset.page === current) b.setAttribute("aria-current", "page");
    else b.removeAttribute("aria-current");
  });
  setRecording(recording);
  drawSpeech();
  drawUpdate();
}

document.querySelector("nav")!.addEventListener("click", (event) => {
  const next = (event.target as HTMLElement).dataset.page;
  if (!next) return;
  current = next;
  draw();
});

state = await lahlah.state();
update = await lahlah.update.state();
loadModel(state.settings.model);
draw();
