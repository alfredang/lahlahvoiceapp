import { contextBridge, ipcRenderer } from "electron";
import type { UpdateInfo } from "../core/appUpdate";
import type { AppState, DictionaryEntry, HudState, Settings } from "../core/types";

const api = {
  state: (): Promise<AppState> => ipcRenderer.invoke("state"),
  saveSettings: (patch: Partial<Settings>): Promise<AppState> => ipcRenderer.invoke("settings", patch),
  saveDictionary: (entries: DictionaryEntry[]): Promise<AppState> => ipcRenderer.invoke("dictionary", entries),
  /** One item, or everything when `id` is null. */
  deleteHistory: (id: string | null): Promise<AppState> => ipcRenderer.invoke("history:delete", id),
  pauseHotkeys: (paused: boolean): Promise<void> => ipcRenderer.invoke("hotkeys:pause", paused),
  toggle: (): Promise<void> => ipcRenderer.invoke("toggle"),
  copy: (text: string): Promise<void> => ipcRenderer.invoke("copy", text),
  level: (level: number): Promise<void> => ipcRenderer.invoke("level", level),
  problem: (message: string): Promise<void> => ipcRenderer.invoke("problem", message),
  result: (raw: string, text: string): Promise<AppState> => ipcRenderer.invoke("result", { raw, text }),
  update: {
    state: (): Promise<UpdateInfo> => ipcRenderer.invoke("update:state"),
    check: (): Promise<UpdateInfo> => ipcRenderer.invoke("update:check"),
    download: (): Promise<UpdateInfo> => ipcRenderer.invoke("update:download"),
    install: (): Promise<void> => ipcRenderer.invoke("update:install"),
    onChange: (listener: (info: UpdateInfo) => void) => ipcRenderer.on("update", (_event, info) => listener(info)),
  },
  onRecord: (listener: (command: { action: "start" | "stop" | "cancel" }) => void) =>
    ipcRenderer.on("record", (_event, command) => listener(command)),
  onHud: (listener: (state: HudState) => void) => ipcRenderer.on("hud", (_event, state) => listener(state)),
};

export type Api = typeof api;
contextBridge.exposeInMainWorld("lahlah", api);
