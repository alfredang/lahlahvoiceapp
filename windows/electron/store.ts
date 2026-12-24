// Settings, dictionary and history: one JSON file in %APPDATA%\LahLah Voice.
import fs from "node:fs";
import path from "node:path";
import { DEFAULT_SETTINGS, type DictionaryEntry, type HistoryItem, type Settings } from "../core/types";

interface Data {
  settings: Settings;
  dictionary: DictionaryEntry[];
  history: HistoryItem[];
}

const HISTORY_LIMIT = 200;

export class Store {
  data: Data = { settings: { ...DEFAULT_SETTINGS }, dictionary: [], history: [] };
  private file: string;

  constructor(folder: string) {
    this.file = path.join(folder, "lahlah-voice.json");
    if (!fs.existsSync(this.file)) return;
    try {
      const saved = JSON.parse(fs.readFileSync(this.file, "utf8"));
      this.data = {
        settings: { ...DEFAULT_SETTINGS, ...saved.settings },
        dictionary: Array.isArray(saved.dictionary) ? saved.dictionary : [],
        history: Array.isArray(saved.history) ? saved.history : [],
      };
    } catch {
      // Keep the unreadable file so nothing is lost, and start fresh.
      fs.renameSync(this.file, `${this.file}.unreadable-${Date.now()}`);
    }
  }

  save() {
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    const tmp = `${this.file}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(this.data, null, 1));
    fs.renameSync(tmp, this.file);
  }

  addHistory(item: HistoryItem) {
    if (!this.data.settings.keepHistory) return;
    this.data.history = [item, ...this.data.history].slice(0, HISTORY_LIMIT);
    this.save();
  }
}
