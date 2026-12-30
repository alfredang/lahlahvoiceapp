// Which version is newer, and the words for where an update stands. Pure: no Electron here.
// The same rules as in LahLah OPC (alfredang/lahlahopc, shared/appUpdate.ts).

export const APP_NAME = "LahLah Voice";

/** The parts of a version as numbers, or null when a part is not a number. */
function parts(version: string): number[] | null {
  const core = version.trim().replace(/^v/i, "").split(/[-+]/)[0];
  if (!core) return null;
  const out: number[] = [];
  for (const p of core.split(".")) {
    if (!/^\d+$/.test(p)) return null;
    out.push(Number(p));
  }
  return out;
}

/** True when version `a` is newer than `b`. A version that cannot be read is never newer, and nothing is newer than it. */
export function isNewer(a: string, b: string): boolean {
  const x = parts(a), y = parts(b);
  if (!x || !y) return false;
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    const d = (x[i] ?? 0) - (y[i] ?? 0);
    if (d !== 0) return d > 0;
  }
  return false;
}

export type UpdateStatus = "none" | "unsupported" | "checking" | "current" | "available" | "downloading" | "ready" | "error";

export interface UpdateState {
  status: UpdateStatus;
  /** The newer version, once one is known. */
  version: string;
  /** How much of the download is here, 0 to 100. */
  percent: number;
  /** Why the last check or download failed. */
  error: string;
}

export const noUpdate = (status: UpdateStatus = "none"): UpdateState => ({ status, version: "", percent: 0, error: "" });

/** Where the update stands, in words. Empty before the first check. */
export function updateText(s: UpdateState): string {
  switch (s.status) {
    case "none": return "";
    case "unsupported": return "Updates come with the installed app.";
    case "checking": return "Checking for updates…";
    case "current": return `${APP_NAME} is up to date.`;
    case "available": return `New version ${s.version} is available.`;
    case "downloading": return `Downloading version ${s.version}: ${Math.round(s.percent)}%`;
    case "ready": return `New version ${s.version} is available. Restart to update.`;
    case "error": return `The update could not be fetched: ${s.error}`;
  }
}

/** Where people download the app by hand. */
export const DOWNLOAD_PAGE = "https://github.com/alfredang/lahlahvoiceapp/releases/latest";

/** What the window shows: where the update stands, and the switch. */
export interface UpdateInfo extends UpdateState {
  auto: boolean;
}
