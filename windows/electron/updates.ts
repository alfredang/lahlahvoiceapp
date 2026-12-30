// Joins the update rules (updater.ts) to electron-updater, which reads latest.yml on the latest GitHub release.
import { app } from "electron";
import electronUpdater from "electron-updater";
import type { UpdateInfo } from "../core/appUpdate";
import { AppUpdater, fakeUpdater, type UpdaterLike } from "./updater";

export function createUpdates(opts: { auto(): boolean; changed(info: UpdateInfo): void }) {
  // Only an installed copy has a release to compare with.
  // Tests only: LAHLAH_UPDATE_FAKE names a version that a stand-in "finds", so no test asks the real release.
  const updater: UpdaterLike | null = app.isPackaged
    ? electronUpdater.autoUpdater
    : process.env.LAHLAH_UPDATE_FAKE !== undefined ? fakeUpdater(process.env.LAHLAH_UPDATE_FAKE) : null;
  const info = (): UpdateInfo => ({ ...updates.state, auto: opts.auto() });
  const updates: AppUpdater = new AppUpdater({
    updater,
    current: app.getVersion(),
    auto: opts.auto,
    changed: () => opts.changed(info()),
    quit: () => app.quit(),
  });
  app.on("will-quit", () => updates.willQuit());
  return { updates, info };
}
