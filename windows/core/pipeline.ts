import { clean } from "./cleaner";
import type { DictionaryEntry, Settings } from "./types";

/** Whisper writes sounds and silence as notes, such as "[BLANK_AUDIO]" or "(music)". They aren't speech. */
export function stripSoundNotes(raw: string): string {
  return raw.replace(/\[[^\]]*\]|\([^)]*\)|♪[^♪]*♪?|\*[^*]*\*/g, " ").replace(/\s+/g, " ").trim();
}

export function applyDictionary(text: string, entries: DictionaryEntry[]): string {
  let output = text;
  for (const entry of entries) {
    for (const spoken of [entry.term, ...entry.soundsLike]) {
      const form = spoken.trim();
      if (!form) continue;
      const escaped = form.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      // Letters on either side mean it's part of a longer word. \b would miss terms such as "C++".
      const pattern = new RegExp(`(?<![\\p{L}\\p{N}])${escaped}(?![\\p{L}\\p{N}])`, "giu");
      output = output.replace(pattern, () => entry.term);
    }
  }
  return output;
}

/** raw transcript → rules → your dictionary */
export function finish(raw: string, settings: Pick<Settings, "language" | "style">, dictionary: DictionaryEntry[]): string {
  return applyDictionary(clean(stripSoundNotes(raw), settings.language, settings.style), dictionary);
}

/** Loudest 50 ms of the recording, 0 to 1. Whisper invents text for silence, so silence never reaches it. */
export function peakLevel(samples: Float32Array, sampleRate = 16000): number {
  const window = Math.round(sampleRate / 20);
  let peak = 0;
  for (let start = 0; start + window <= samples.length; start += window) {
    let sum = 0;
    for (let i = start; i < start + window; i++) sum += samples[i] * samples[i];
    peak = Math.max(peak, Math.sqrt(sum / window));
  }
  return peak;
}
