// The app keeps itself up to date from the latest release of its download repository.
// This file holds the rules (when to check, when to download, what to show); the downloading and installing is
// electron-updater's, handed in so the rules can be tested without it.
import { isNewer, noUpdate, type UpdateState, type UpdateStatus } from "../core/appUpdate";

/** The part of electron-updater this app uses. */
export interface UpdaterLike {
  autoDownload: boolean;
  autoInstallOnAppQuit: boolean;
  on(event: string, listener: (...args: any[]) => void): unknown;
  checkForUpdates(): Promise<unknown>;
  downloadUpdate(): Promise<unknown>;
  quitAndInstall(silent?: boolean, runAfter?: boolean): void;
}

export const FIRST_CHECK = 10_000;
export const CHECK_EVERY = 4 * 3_600_000;

const reason = (e: unknown) => (e instanceof Error ? e.message : String(e)).split("\n")[0].trim().slice(0, 200) || "unknown error";

export interface AppUpdaterDeps {
  /** Null in a copy that was not installed: there is nothing to update. */
  updater: UpdaterLike | null;
  current: string;
  /** The switch "Update automatically". */
  auto(): boolean;
  changed(state: UpdateState): void;
  /** Quits the app. The person can still say no, for example to save a document first. */
  quit(): void;
}

export class AppUpdater {
  state: UpdateState;
  private timers: ReturnType<typeof setTimeout>[] = [];
  private checking: Promise<UpdateState> | null = null;
  private restarting = false;

  constructor(private deps: AppUpdaterDeps) {
    this.state = noUpdate(deps.updater ? "none" : "unsupported");
    const u = deps.updater;
    if (!u) return;
    u.autoInstallOnAppQuit = true;
    // The switch is read at each check, not here: the settings may not be loaded yet.
    u.on("update-available", (info: { version?: string }) => {
      const version = String(info?.version ?? "");
      if (!isNewer(version, deps.current)) return this.set({ ...noUpdate("current") });
      // With the switch on the download has started already.
      this.set({ status: u.autoDownload ? "downloading" : "available", version, percent: 0, error: "" });
    });
    u.on("update-not-available", () => { if (!this.holds()) this.set(noUpdate("current")); });
    u.on("download-progress", (p: { percent?: number }) => {
      if (this.state.status !== "downloading") return;
      this.set({ ...this.state, status: "downloading", percent: Math.max(0, Math.min(100, Number(p?.percent) || 0)) });
    });
    u.on("update-downloaded", (info: { version?: string }) => {
      const version = String(info?.version ?? this.state.version);
      if (isNewer(version, deps.current)) this.set({ status: "ready", version, percent: 100, error: "" });
    });
    u.on("error", (e: unknown) => { if (this.state.status !== "ready") this.set({ ...this.state, status: "error", error: reason(e) }); });
  }

  private is(status: UpdateStatus) { return this.state.status === status; }

  /** A download that is going or done is not thrown away by a later check. */
  private holds() { return this.state.status === "downloading" || this.state.status === "ready"; }

  private set(next: UpdateState) {
    this.state = next;
    this.deps.changed(next);
  }

  /** Checks 10 seconds after the start and every 4 hours. */
  start() {
    if (!this.deps.updater) return;
    this.timers.push(setTimeout(() => void this.check(), FIRST_CHECK), setInterval(() => void this.check(), CHECK_EVERY));
  }

  stop() {
    for (const t of this.timers) clearTimeout(t);
    this.timers = [];
  }

  check(): Promise<UpdateState> {
    const u = this.deps.updater;
    if (!u || this.holds()) return Promise.resolve(this.state);
    if (this.checking) return this.checking;
    u.autoDownload = this.deps.auto();
    this.set({ ...noUpdate("checking") });
    this.checking = u.checkForUpdates().then(
      () => {
        // A feed that answered without an event (no newer version) leaves the app up to date.
        if (this.state.status === "checking") this.set(noUpdate("current"));
        return this.state;
      },
      (e) => {
        if (this.state.status !== "ready" && this.state.status !== "error") this.set({ ...this.state, status: "error", error: reason(e) });
        return this.state;
      },
    ).finally(() => { this.checking = null; });
    return this.checking;
  }

  /** "Download and install", and what turning the switch on does for a version that is waiting. */
  async download(): Promise<UpdateState> {
    const u = this.deps.updater;
    if (!u || this.state.status !== "available") return this.state;
    this.set({ ...this.state, status: "downloading", percent: 0 });
    try {
      await u.downloadUpdate();
    } catch (e) {
      if (!this.is("ready")) this.set({ ...this.state, status: "error", error: reason(e) });
    }
    return this.state;
  }

  /** The switch changed. */
  autoChanged() {
    const u = this.deps.updater;
    if (!u) return;
    u.autoDownload = this.deps.auto();
    if (u.autoDownload && this.state.status === "available") void this.download();
  }

  /** "Restart to update": the app quits first, and the installer starts only once nothing is open any more. */
  install() {
    if (!this.deps.updater || this.state.status !== "ready") return;
    this.restarting = true;
    this.deps.quit();
  }

  /** The person chose not to quit after all. The update is still installed at the next quit. */
  stayed() { this.restarting = false; }

  /** Every window is closed and the app is about to end. */
  willQuit() {
    if (!this.restarting) return;
    this.restarting = false;
    this.deps.updater?.quitAndInstall(true, true);
  }
}

/** Tests only: an updater that finds the given version, downloads it in three steps and never installs. */
export function fakeUpdater(version: string, fail = ""): UpdaterLike {
  const listeners: Record<string, ((...args: any[]) => void)[]> = {};
  const emit = (event: string, ...args: unknown[]) => { for (const l of listeners[event] ?? []) l(...args); };
  const self: UpdaterLike = {
    autoDownload: true,
    autoInstallOnAppQuit: true,
    on(event, listener) { (listeners[event] ??= []).push(listener); return self; },
    async checkForUpdates() {
      if (fail) throw new Error(fail);
      if (!version) return void emit("update-not-available", {});
      emit("update-available", { version });
      if (self.autoDownload) await self.downloadUpdate();
    },
    async downloadUpdate() {
      for (const percent of [33.3, 66.6, 100]) emit("download-progress", { percent });
      emit("update-downloaded", { version });
    },
    quitAndInstall() { emit("installed"); },
  };
  return self;
}
