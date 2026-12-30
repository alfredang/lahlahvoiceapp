export type WritingStyle = "natural" | "veryCasual";

export interface DictionaryEntry {
  term: string;
  soundsLike: string[];
}

export interface HistoryItem {
  id: string;
  date: number;
  raw: string;
  text: string;
}

export interface Settings {
  hotkey: string; // Electron accelerator
  pasteLastHotkey: string;
  language: string; // Whisper language code
  model: ModelId;
  style: WritingStyle;
  keepHistory: boolean;
  startWithWindows: boolean;
  autoUpdate: boolean;
}

export type ModelId = "fast" | "accurate";

/** Multilingual Whisper models, downloaded once from Hugging Face. */
export const MODELS: Record<ModelId, { repo: string; title: string; note: string }> = {
  fast: { repo: "onnx-community/whisper-base", title: "Fast", note: "Works well on most PCs." },
  accurate: { repo: "onnx-community/whisper-small", title: "More accurate", note: "Bigger download, and slower on older PCs." },
};

export const LANGUAGES: [code: string, title: string][] = [
  ["en", "English"], ["zh", "Chinese (Mandarin)"], ["ms", "Malay"], ["ta", "Tamil"], ["id", "Indonesian"],
  ["hi", "Hindi"], ["ja", "Japanese"], ["ko", "Korean"], ["th", "Thai"], ["vi", "Vietnamese"],
  ["tl", "Filipino"], ["fr", "French"], ["de", "German"], ["es", "Spanish"], ["it", "Italian"], ["pt", "Portuguese"],
];

export const DEFAULT_SETTINGS: Settings = {
  hotkey: "Alt+1",
  pasteLastHotkey: "Alt+3",
  language: "en",
  model: "fast",
  style: "natural",
  keepHistory: true,
  startWithWindows: false,
  autoUpdate: true,
};

export interface AppState {
  settings: Settings;
  dictionary: DictionaryEntry[];
  history: HistoryItem[];
  version: string;
  platform: string;
  hotkeyProblem: string | null;
}

export type HudState =
  | { kind: "hidden" }
  | { kind: "starting" }
  | { kind: "listening"; level: number; held: boolean }
  | { kind: "writing" }
  | { kind: "message"; text: string };
