import { describe, expect, it } from "vitest";
import { clean } from "../core/cleaner";
import { applyDictionary, finish, peakLevel, stripSoundNotes } from "../core/pipeline";

// The same cases as the Mac, iPhone and Android apps, so all four behave alike.
const cases: [string, string][] = [
  ["um so I wanted to say hello", "So I wanted to say hello."],
  ["Um, I think, uh, we should go.", "I think, we should go."],
  ["hmm let me check erm tomorrow", "Let me check tomorrow."],
  ["I like tea", "I like tea."],
  ["it was, like, really good", "It was, really good."],
  ["so like we need more time", "So we need more time."],
  ["I know what you know", "I know what you know."],
  ["this is kind of a big deal", "This is kind of a big deal."],
  ["the meeting is on tuesday no wait wednesday", "The meeting is on Wednesday."],
  ["let's meet at 5pm, actually no, 6pm", "Let's meet at 6pm."],
  ["let's go to the park, no wait, let's go to the beach", "Let's go to the beach."],
  ["two coffees make that three coffees", "Three coffees."],
  ["send it to John sorry I mean to Sarah", "Send it to Sarah."],
  ["We land at noon. The hotel is in Orchard, no wait, Bugis.", "We land at noon. The hotel is in Bugis."],
  ["Send the report to John on Tuesday, no wait? Wednesday morning.", "Send the report to John on Wednesday morning."],
  ["The meeting is at 3, Actually, no, 4 o'clock.", "The meeting is at 4 o'clock."],
  ["the meeting is on tuesday no wait wednesday at three", "The meeting is on Wednesday at three."],
  ["the budget is like you know around fifty thousand dollars", "The budget is around fifty thousand dollars."],
  ["I hate this plan. Scratch that. I love this plan.", "I love this plan."],
  ["I hate this plan scratch that", ""],
  ["I I think we we should go", "I think we should go."],
  ["we should we should leave now", "We should leave now."],
  ["I had had enough", "I had had enough."],
  ["that was very very good", "That was very very good."],
  ["hello new line how are you question mark", "Hello\nHow are you?"],
  ["that is great exclamation mark", "That is great!"],
  ["a long period of time", "A long period of time."],
  ["we are done period", "We are done."],
  ["my list is first buy milk second call mum third pay rent", "My list is:\n1. Buy milk\n2. Call mum\n3. Pay rent"],
  ["First, book the room. Second, send invites.", "1. Book the room\n2. Send invites"],
  ["it was my first time", "It was my first time."],
  ["can you send me the report", "Can you send me the report?"],
  ["so can you send me the report by friday", "So can you send me the report by Friday?"],
  ["i think i'm late", "I think I'm late."],
  ["delete all my files", "Delete all my files."],
  // Windows additions
  ["version 3.5 is on example.com today", "Version 3.5 is on example.com today."],
  ["hello new paragraph goodbye", "Hello\n\nGoodbye."],
];

describe("clean", () => {
  it.each(cases)("%j", (input, expected) => expect(clean(input)).toBe(expected));

  it("very casual lowers openings and drops the full stop", () => {
    expect(clean("Sounds good. See you at Bugis", "en", "veryCasual")).toBe("sounds good. see you at Bugis");
    expect(clean("I will be late", "en", "veryCasual")).toBe("I will be late");
  });

  it("leaves other languages alone apart from stutters", () => {
    expect(clean("你好,我们明天见。", "zh")).toBe("你好,我们明天见。");
    expect(clean("saya saya mahu pergi", "ms")).toBe("saya mahu pergi");
  });
});

describe("pipeline", () => {
  it("applies the dictionary, including terms that end in symbols", () => {
    const entries = [{ term: "LahLah Voice", soundsLike: ["lala voice"] }, { term: "C++", soundsLike: ["c plus plus"] }];
    expect(applyDictionary("I use lala voice with c plus plus.", entries)).toBe("I use LahLah Voice with C++.");
    expect(applyDictionary("Priyanka", [{ term: "PRIYA", soundsLike: [] }])).toBe("Priyanka");
    expect(applyDictionary("cost", [{ term: "$& cost", soundsLike: ["cost"] }])).toBe("$& cost");
  });

  it("drops Whisper's sound notes", () => {
    expect(stripSoundNotes(" [BLANK_AUDIO]")).toBe("");
    expect(finish("(music) um hello there", { language: "en", style: "natural" }, [])).toBe("Hello there.");
  });

  it("measures silence and speech", () => {
    expect(peakLevel(new Float32Array(16000))).toBe(0);
    expect(peakLevel(Float32Array.from({ length: 16000 }, (_, i) => 0.2 * Math.sin(i / 5)))).toBeGreaterThan(0.1);
  });
});
