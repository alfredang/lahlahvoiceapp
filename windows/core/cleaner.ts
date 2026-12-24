// The rule-based editing layer, ported from LahLah Voice for Android and Mac.
//
// Rules favour keeping a word over deleting one the speaker meant: "I like tea" keeps "like", and only
// filler uses such as ", like," or "so like" are removed.
import type { WritingStyle } from "./types";

export function clean(raw: string, language = "en", style: WritingStyle = "natural"): string {
  let text = raw.trim();
  if (!text) return "";
  const english = language.toLowerCase().startsWith("en");
  if (english) {
    text = applyDeletions(text);
    text = removeFillers(text);
    text = applyBacktracks(text);
    text = removeRepeats(text);
    text = applySpokenPunctuation(text);
    text = formatNumberedList(text);
  } else {
    text = removeRepeats(text);
  }
  text = tidy(text);
  if (english) {
    text = fixCapitalisation(text);
    text = addMissingEndPunctuation(text);
  }
  return applyStyle(text, style);
}

const isWord = (c: string | undefined) => !!c && /[\p{L}\p{N}]/u.test(c);
const normalise = (word: string) => word.toLowerCase().replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "");
const words = (text: string) => text.split(" ").filter(Boolean);

/** Index just past the last sentence end in `text`, or 0. */
function lastSentenceStart(text: string): number {
  let end = 0;
  for (const m of text.matchAll(/[.!?]\s/g)) end = m.index + m[0].length;
  return end;
}

// ---- Fillers

function removeFillers(text: string): string {
  const parenthetical = "(?:like|you know|i mean|you see|sort of|kind of|basically|literally|honestly)";
  return text
    .replace(/\b(?:u+h+m*|u+m+|e+r+m+|e+r+|a+h+|h+m+|m+h*m+|e+h+)\b[,.…]*/gim, "")
    .replace(new RegExp(`,\\s*${parenthetical}\\s*,`, "gim"), ",")
    .replace(/(^|[.!?]\s+)(?:so\s+)?(?:like|you know|basically|well)\s*,\s*/gim, "$1")
    .replace(/\b(so|and|but|because)\s+like\b,?/gim, "$1")
    .replace(/,\s*you know(?=[.!?]|$)/gim, "")
    .replace(/\b(?:you know\s+like|like\s+you know)\b,?/gim, "")
    .replace(/\blike(?=\s+(?:around|about|maybe|roughly|almost|nearly)\b)\s*/gim, "")
    .replace(/^(?:so|okay so|ok so|right so),\s+/gim, "");
}

// ---- Corrections

/** "scratch that" deletes the sentence (or clause) spoken just before it. */
function applyDeletions(input: string): string {
  let text = input;
  for (let guard = 0; guard < 8; guard++) {
    const m = /\b(?:scratch that|delete that|forget that|never mind that|strike that)\b[,.]?/i.exec(text);
    if (!m) break;
    const before = text.slice(0, m.index).replace(/^[ ,.]+|[ ,.]+$/g, "");
    const after = text.slice(m.index + m[0].length).trim();
    text = (before.slice(0, lastSentenceStart(before)) + after).trim();
  }
  return text;
}

const BACKTRACK =
  /(?:,|\.|\s)\s*(?:no,?\s+wait|wait,?\s+no|actually,?\s+no|no,?\s+actually|no,?\s+sorry|sorry,?\s+no|oh,?\s+no,?\s+wait|sorry,?\s+i\s+mean|or\s+rather|i\s+meant|i\s+mean|make\s+that|correction|let\s+me\s+rephrase|rather|wait|actually(?=,?\s+(?:let'?s|let\s+us|make|i'?ll|we'?ll|it'?s|at|on|in)\b))[,.:?!]?\s+/i;

/** "X no wait Y": Y replaces the part of X it corrects. */
function applyBacktracks(input: string): string {
  let text = input;
  for (let guard = 0; guard < 8; guard++) {
    const m = BACKTRACK.exec(text);
    if (!m) break;
    const before = text.slice(0, m.index);
    const after = text.slice(m.index + m[0].length);
    const stop = /[.!?](\s|$)/.exec(after);
    const correction = after.slice(0, stop ? stop.index : after.length);
    if (!correction.trim() || !before.trim()) break;
    const start = lastSentenceStart(before);
    text = before.slice(0, start) + merge(before.slice(start), correction) + after.slice(correction.length);
  }
  return text;
}

const CONNECTIVES = new Set(["the", "a", "an", "and", "to", "of"]);
const PREPOSITIONS = new Set(["at", "on", "in", "by", "to", "from", "for", "with", "before", "after", "until", "the", "a", "an"]);

function merge(clause: string, correction: string): string {
  const said = words(clause);
  const fix = words(correction);
  if (!fix.length) return clause;
  const first = normalise(fix[0]);

  // The correction restarts from a word already said: cut back to that word.
  const anchor = said.map(normalise).lastIndexOf(first);
  if (anchor >= 0 && (!CONNECTIVES.has(first) || fix.length > 1)) return [...said.slice(0, anchor), ...fix].join(" ");

  // Otherwise replace the same number of trailing words, at most two.
  let replaced = Math.min(fix.length, 2, said.length);
  if (replaced === 2 && PREPOSITIONS.has(normalise(said[said.length - 2])) && !PREPOSITIONS.has(first)) replaced = 1;
  return [...said.slice(0, said.length - replaced), ...fix].join(" ");
}

const ALLOWED_DOUBLES = new Set(["had", "that", "very", "so", "really", "bye", "no", "yes", "ha"]);

/** "I I think" → "I think", "we should we should go" → "we should go". */
function removeRepeats(input: string): string {
  const list = words(input);
  if (list.length < 2) return input;
  for (let changed = true; changed; ) {
    changed = false;
    for (let n = Math.min(5, Math.floor(list.length / 2)); n >= 1; n--) {
      for (let i = 0; i + 2 * n <= list.length; ) {
        const a = list.slice(i, i + n).map(normalise);
        const b = list.slice(i + n, i + 2 * n).map(normalise);
        const same = a.every((w, k) => w && w === b[k]);
        const endsSentence = /[.!?]$/.test(list[i + n - 1]);
        if (same && !endsSentence && !(n === 1 && ALLOWED_DOUBLES.has(a[0]))) {
          list.splice(i, n);
          changed = true;
        } else i++;
      }
    }
  }
  return list.join(" ");
}

// ---- Spoken formatting

function applySpokenPunctuation(text: string): string {
  return text
    .replace(/[,.]?\s*\bnew paragraph\b[,.]?\s*/gi, "\n\n")
    .replace(/[,.]?\s*\bnew line\b[,.]?\s*/gi, "\n")
    .replace(/[,.]?\s*\bquestion mark\b/gi, "?")
    .replace(/[,.]?\s*\bexclamation (?:mark|point)\b/gi, "!")
    .replace(/[,.]?\s*\bfull stop\b/gi, ".")
    .replace(/\s+\bcomma\b(?=\s+\w)/gi, ",")
    // "period" is also an ordinary noun, so it only counts at the very end.
    .replace(/\s+\bperiod\b[.]?\s*$/i, ".");
}

const ORDINALS = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"];

/** "first buy milk second call mum third pay rent" becomes a numbered list. */
function formatNumberedList(input: string): string {
  if (input.includes("\n")) return input;
  const found: { start: number; end: number }[] = [];
  let from = 0;
  for (const ordinal of ORDINALS) {
    const pattern = new RegExp(`(?:^|(?<=[\\s,.:;]))${ordinal}(?:ly)?\\b(?:\\s+of\\s+all)?[,:]?\\s+`, "gi");
    pattern.lastIndex = from;
    const m = pattern.exec(input);
    if (!m) break;
    from = m.index + m[0].length;
    found.push({ start: m.index, end: from });
  }
  if (found.length < 2) return input;

  const lines: string[] = [];
  const intro = input.slice(0, found[0].start).replace(/^[ ,.;:]+|[ ,.;:]+$/g, "");
  if (intro) lines.push(`${intro}:`);
  for (let i = 0; i < found.length; i++) {
    const last = i === found.length - 1;
    let item = input.slice(found[i].end, last ? input.length : found[i + 1].start).replace(/^[ ,;:\n]+|[ ,;:\n]+$/g, "");
    item = item.replace(/\.$/, "");
    if (!last) item = item.replace(/,?\s+(?:and then|and|then)$/i, "");
    if (!item) return input;
    lines.push(`${i + 1}. ${item[0].toUpperCase()}${item.slice(1)}`);
  }
  return lines.join("\n");
}

// ---- Tidying

function tidy(text: string): string {
  return text
    .replace(/[ \t]+/g, " ")
    .replace(/[ \t]+([,.!?;:])/g, "$1")
    .replace(/,(?:\s*,)+/g, ",")
    .replace(/([.!?])[ \t]*[,.]+/g, "$1")
    .replace(/,\s*([.!?])/g, "$1")
    .replace(/^[\s,.;:]+/, "")
    .replace(/[ \t]*\n[ \t]*/g, "\n")
    .trim();
}

const PROPER_NOUNS = [
  "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "april",
  "june", "july", "august", "september", "october", "november", "december",
];

function fixCapitalisation(input: string): string {
  const text = input.replace(/\bi\b(?=(?:'[a-z]+)?(?:\s|[,.!?]|$))/g, "I");
  let result = "";
  let capitalise = true;
  let previous = "";
  const characters = [...text];
  characters.forEach((c, i) => {
    if (capitalise && /\p{L}/u.test(c)) {
      result += c.toUpperCase();
      capitalise = false;
    } else {
      result += c;
      // "3.5" and "example.com" are not sentence ends.
      if (c === "\n" || (/[.!?]/.test(c) && !isWord(characters[i + 1]))) capitalise = true;
      else if (isWord(c) && previous !== "\n" && !/\d/.test(c)) capitalise = false;
    }
    previous = c;
  });
  return result.replace(new RegExp(`\\b(?:${PROPER_NOUNS.join("|")})\\b`, "gi"), (w) => w[0].toUpperCase() + w.slice(1).toLowerCase());
}

const QUESTION_OPENERS = new Set([
  "who", "what", "when", "where", "why", "how", "which", "can", "could", "would", "should", "do", "does", "did", "is",
  "are", "was", "were", "will", "shall", "have", "has", "may", "am", "isn't", "aren't", "don't", "doesn't", "won't", "can't",
]);
const LEAD_INS = new Set(["so", "and", "but", "okay", "ok", "well", "hey"]);

function addMissingEndPunctuation(text: string): string {
  if (!isWord(text.at(-1)) || /^1\. |\n1\. /.test(text)) return text;
  const line = text.split("\n").at(-1)!;
  const opener = words(line.slice(lastSentenceStart(line))).map(normalise).find((w) => !LEAD_INS.has(w));
  return text + (opener && QUESTION_OPENERS.has(opener) ? "?" : ".");
}

function applyStyle(text: string, style: WritingStyle): string {
  if (style !== "veryCasual" || text.includes("\n")) return text;
  return text
    .replace(/(^|[.!?]\s+)(\p{Lu})(?=(\p{L}*))/gu, (all, lead: string, letter: string, rest: string) =>
      letter === "I" && !rest ? all : lead + letter.toLowerCase())
    .replace(/\.$/, "");
}
