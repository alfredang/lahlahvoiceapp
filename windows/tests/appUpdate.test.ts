// The version, which one is newer, and how the desktop app updates itself.
import { describe, expect, it } from "vitest";
import { isNewer, noUpdate, updateText, type UpdateState } from "../core/appUpdate";
import { AppUpdater, fakeUpdater, type UpdaterLike } from "../electron/updater";

describe("which version is newer", () => {
  it("compares the parts as numbers from the left", () => {
    for (const [a, b] of [["4.21.0", "4.20.0"], ["4.10.0", "4.9.9"], ["v4.21.0", "4.20.9"], ["5", "4.99"]]) expect(isNewer(a, b), `${a} > ${b}`).toBe(true);
    for (const [a, b] of [["4.4", "4.4.0"], ["4.21.0-beta", "4.21.0"], ["4.20.0", "4.21.0"], ["abc", "1.0"], ["1.0", "abc"], ["", "1.0"], ["", ""]]) expect(isNewer(a, b), `${a} > ${b}`).toBe(false);
  });

  it("says where the update stands", () => {
    const s = (patch: Partial<UpdateState>) => updateText({ ...noUpdate(), ...patch });
    expect(s({ status: "none" })).toBe("");
    expect(s({ status: "checking" })).toBe("Checking for updates…");
    expect(s({ status: "current" })).toBe("LahLah Voice is up to date.");
    expect(s({ status: "available", version: "4.21.0" })).toBe("New version 4.21.0 is available.");
    expect(s({ status: "downloading", version: "4.21.0", percent: 41.6 })).toBe("Downloading version 4.21.0: 42%");
    expect(s({ status: "ready", version: "4.21.0" })).toBe("New version 4.21.0 is available. Restart to update.");
    expect(s({ status: "error", error: "net::ERR_INTERNET_DISCONNECTED" })).toBe("The update could not be fetched: net::ERR_INTERNET_DISCONNECTED");
    expect(s({ status: "unsupported" })).toBe("Updates come with the installed app.");
  });
});

describe("the desktop app updates itself", () => {
  const make = (updater: UpdaterLike | null, auto = true) => {
    const seen: string[] = [];
    const box = { auto, quit: 0 };
    const app = new AppUpdater({ updater, current: "4.20.0", auto: () => box.auto, changed: (s) => seen.push(updateText(s)), quit: () => { box.quit++; } });
    return { app, seen, box };
  };

  it("downloads a newer version by itself and waits for the person to restart", async () => {
    const u = fakeUpdater("4.21.0");
    let installed = 0;
    u.on("installed", () => installed++);
    const { app, seen, box } = make(u);
    await app.check();
    expect(seen).toEqual(["Checking for updates…", "Downloading version 4.21.0: 0%", "Downloading version 4.21.0: 33%", "Downloading version 4.21.0: 67%", "Downloading version 4.21.0: 100%", "New version 4.21.0 is available. Restart to update."]);
    expect(installed).toBe(0);
    // A later check keeps the version that is ready.
    await app.check();
    expect(app.state.status).toBe("ready");
    // The installer waits until the app has really quit, and does not start when the person stays.
    app.install();
    expect([box.quit, installed]).toEqual([1, 0]);
    app.stayed();
    app.willQuit();
    expect(installed).toBe(0);
    app.install();
    app.willQuit();
    expect([box.quit, installed]).toEqual([2, 1]);
  });

  it("only tells about it with the switch off, until the person asks", async () => {
    const { app, seen, box } = make(fakeUpdater("4.21.0"), false);
    await app.check();
    expect(seen).toEqual(["Checking for updates…", "New version 4.21.0 is available."]);
    app.install();
    expect(box.quit).toBe(0);
    await app.download();
    expect(app.state).toMatchObject({ status: "ready", version: "4.21.0" });
  });

  it("starts the download when the switch is turned on for a version that waits", async () => {
    const { app, box } = make(fakeUpdater("4.21.0"), false);
    await app.check();
    box.auto = true;
    app.autoChanged();
    await Promise.resolve();
    expect(app.state.status).toBe("ready");
  });

  it("is up to date when the release is the same or older, and says why a check failed", async () => {
    for (const v of ["", "4.20.0", "4.19.0"]) {
      const { app } = make(fakeUpdater(v));
      expect((await app.check()).status, v).toBe("current");
    }
    const { app } = make(fakeUpdater("4.21.0", "net::ERR_INTERNET_DISCONNECTED\n    at somewhere"));
    expect(updateText(await app.check())).toBe("The update could not be fetched: net::ERR_INTERNET_DISCONNECTED");
    // The next check starts again.
    expect((await app.check()).status).toBe("error");
  });

  it("has nothing to update in a copy that was not installed", async () => {
    const { app, seen } = make(null);
    expect(updateText(await app.check())).toBe("Updates come with the installed app.");
    app.start();
    app.install();
    expect(seen).toEqual([]);
  });
});
