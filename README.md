# LahLah Voice

Say what you mean, in any app. LahLah Voice turns natural speech into finished text: it removes pause
fillers and false starts, follows spoken corrections ("Tuesday, no wait, Wednesday"), and writes what
you intended. Everything runs on the device, using Apple's speech recognition and Apple Intelligence,
with an optional open model (Qwen3.5 through MLX) as the primary model or the fallback.

![LahLah Voice on the Mac](screenshot.png)

| | Mac | iPhone and iPad |
|---|---|---|
| Works in | Any app, by pasting into the focused text field | Any app, through a custom keyboard |
| Start dictating | Hold 🌐 Fn, double-tap it, or press Option+1 | Tap the mic on the keyboard |
| Edit by voice | Option+2 on selected text | Not available |
| Models | Apple Intelligence, Qwen3.5 2B, 4B or 9B; primary + fallback | Apple Intelligence, Qwen3.5 2B; primary + fallback |
| Style | Automatic per app category | Chosen on the keyboard |
| Distribution | DMG on the [releases page](https://github.com/alfredang/LahLahVoice/releases/latest) | [App Store](https://apps.apple.com/app/id6831292594) |

There is also a [Windows app](#windows-app) in `windows/`, and an Android app on
[Google Play](https://play.google.com/store/apps/details?id=sg.com.tertiarycourses.lahlahvoice).

Website: <https://alfredang.github.io/LahLahVoice/>

[![Latest version](https://img.shields.io/github/v/release/alfredang/LahLahVoice?label=latest%20version&color=e8743b)](https://github.com/alfredang/LahLahVoice/releases/latest)

**Updates:** From version 1.2.0, the Mac and Windows apps update themselves. A new version is put in place when you quit, or
straight away with **Restart to update**. Your version is at the bottom left of the window and in Settings. Older versions do not have this, so
install the newest one once by hand.

The Android code (voice keyboard, Gemini Nano) lives in its own repo:
[LahLahVoiceAndroid](https://github.com/alfredang/LahLahVoiceAndroid).

## Mac features

- **Hotkeys you choose:** hold to talk, hands-free, edit selection, paste last dictation, open
  scratchpad and open LahLah Voice. Combinations can use up to 3 keys or a mouse button. The defaults are below.
- **Transforms:** saved instructions that rewrite selected text with one key press. A hotkey you
  press while setting one is kept even if you leave the page.
- **Scratchpad:** a floating window for rough notes.
- **Personalize:** dictionary, snippets, and a writing style for each type of app. AI assistants
  default to **Clear and concise**, which turns thinking aloud into clear sentences without losing a
  point or question, and fixes words the recogniser clearly misheard.
- **About You:** notes the model should know (your work, topics, spelling preferences), each for
  every app or one kind of app, plus a sample of your writing to match. They help it hear the right
  word and are never added to your text.
- **Learn words I correct** (off by default): if you fix a misheard word after a paste, that word is
  added to your dictionary.
- **Sending like a voice message:** while listening hands-free, Space or the Send button on the pill
  finishes, pastes and presses Return.
- **Notes and insights:** voice notes with Apple Intelligence summaries, and usage by app.
- **Wiki LLM and Planner:** their agent panels have a mic button that starts and stops hands-free
  dictation into the agent's terminal. It works over a local notification (`RemoteControl`) that's
  only accepted while one of those two apps is in front.
- **Several languages at once** (Mac, iPhone and iPad): choose a main language and up to two more, such as
  English and Mandarin. Each dictation is written in the language you spoke, with no switching, and
  can move between Mandarin and English. In Singapore and Malaysia, Mandarin is suggested alongside
  English.
- **Your names, spelt right:** dictionary words are matched by sound and spelling, so "Bai Lebar" is
  written "Paya Lebar". Misspelled everyday English in Mandarin speech is corrected too, and a
  dictionary word you didn't say is never added (Mac, iPhone and iPad, from 1.1.2).
- **Silence writes nothing:** a pause or an "um" on its own adds no text and no history entry
  (Mac, iPhone, iPad and Android, from 1.1.1).
- **Optional settings:** start and stop sounds, muting speakers while dictating, a "press enter" voice
  command, and spelling names from the text box you're writing in.

| Default key | Action |
|---|---|
| Hold 🌐 Fn | Dictate until you let go |
| Double-tap 🌐 Fn, or Option+1 | Hands-free; press again to stop |
| Option+2 | Speak an edit to the selected text |
| Option+3 | Paste your last dictation |
| Option+4 | Open the scratchpad |
| Option+L | Open the LahLah Voice window |
| Esc | Cancel |

While Fn is a LahLah hotkey, its 🌐 press is kept from the app in front, so it never opens Emoji &
Symbols over the listening pill.

## Windows app

Hold Alt+1 and speak, or tap it to start and stop, and the finished text is typed into the program
you're using. Alt+3 pastes the last dictation and Esc cancels. It has a dictionary, history and two
writing styles. It's an Electron app: Whisper (`onnx-community/whisper-base`, about 80 MB, downloaded
once) hears the speech on the PC, then the same kind of cleanup rules remove fillers and follow corrections.

```bash
cd windows && npm ci
npm test                                       # Cleanup rules and pipeline
npm start                                      # Run it, also works on a Mac
npm run e2e                                    # Drive the real app with a recording
npm run dist:win                               # release/LahLah-Voice-windows.exe
```

The `Windows app` GitHub workflow installs the EXE on a real Windows machine and dictates into another
program. Limits: no AI rewriting, one language at a time, it can't type into programs running as
administrator, it doesn't detect password fields, and the installer isn't code-signed.

## How it works

```
Microphone → SpeechAnalyzer (on-device) → rule-based cleanup → misheard words → Foundation Models → your dictionary → text
```

- **Language** (`SpeechEngine`): Apple's recognisers can't tell which language is being spoken, so
  one recogniser per chosen language hears the same audio, and the transcript they're most
  confident in wins. iOS runs only two at once ("Maximum number of recognizers reached"), so any
  others hear a recording as soon as you stop, which takes a fraction of a second.
- **Mandarin with another language:** the Mandarin recogniser hears English words but garbles whole
  English sentences. Those stretches are taken from the English recogniser, by word times, and each
  language is edited on its own so nothing gets translated.
  Test it with `swift run novavoice-eval --file a.aiff --languages en-SG,zh-CN`.
- **Rules** (`TranscriptCleaner`) always run. They handle fillers, stutters, spoken corrections, lists
  and punctuation.
- **Misheard words** (`MisheardWords`): Apple's recogniser ignores a list of names, so what it heard is
  compared with your dictionary by spelling and sound afterwards ("Bai Lebar" → "Paya Lebar"). In
  Chinese speech, misspelled everyday English is respelled too ("updit" → "update"). Doubtful words
  are left alone. The model is only told the dictionary words that were said, so it can't add others.
- **Apple Intelligence** (`AppleIntelligenceEditor`) then recovers intent and adjusts tone. Its output
  is rejected if it drifts from what was said, such as answering a dictated question or inventing a
  number. Any failure falls back to the rule-based text, so dictation still works.
- **Primary and fallback model** (Settings › Dictation): Apple Intelligence or an open Qwen3.5 model
  (`MLXCleanupModel`, downloaded once from Hugging Face) as the primary, and the other as the
  fallback. The fallback runs when the primary is unavailable, declines, or fails the faithfulness
  check. On the iPhone the model runs on the CPU in the background (iOS allows no GPU work there) and
  is skipped when less than 2.5 GB of memory is free.
- **Pasting** puts the text on the clipboard as a promise, which only an app can fulfil by asking for
  it. If nothing asks, the paste failed, so the text stays on the clipboard and a message says so.
  Password fields are refused.

### Why the iPhone app is built the way it is

- Dictation happens inside the keyboard, so you never leave your chat. iOS refuses a keyboard's own
  audio engine, but lets a web view in the keyboard record with the app's microphone permission.
  `WebMicrophone` is that web view: a few lines of local page that load nothing, whose sound goes
  straight to Apple's recogniser. Apple doesn't document this, so test it on a real iPhone with
  each new iOS.
- If the microphone won't start there (Lockdown Mode, for example), the mic opens LahLah Voice, which
  holds the audio session in the background. A Live Activity shows when it's open, audio between
  dictations is discarded, and it closes when idle. iOS has no public way to return to the previous
  app by itself, so the screen shows how: ◀ at the top left, or a swipe along the home bar.
- App Review guideline 4.4.1 requires a keyboard to work for typing without Full Access, so it's a
  complete keyboard. The same guideline says keyboards must not launch other apps; opening the
  keyboard's own app is a grey area, so check it before each App Store submission.
- Keyboard and app talk through an App Group and Darwin notifications (`SessionBridge`).

## Layout

| Path | Contents |
|---|---|
| `Packages/NovaVoiceCore` | Pipeline, hotkey rules, speech engine, audio capture, storage, tests |
| `Packages/NovaVoiceCore/Sources/NovaVoiceBridge` | Keyboard-to-app link, kept small for the keyboard's memory limit |
| `Packages/NovaVoiceCore/Sources/NovaVoiceLocalModel` | Open Qwen3.5 models through MLX, linked by the apps only |
| `Apps/macOS` | Main window, global hotkeys, overlay pill, pasting |
| `Apps/iOS` | iPhone and iPad app, and voice session |
| `Apps/Shared` | Brand styling and screens used by both apps |
| `Extensions/Keyboard`, `Extensions/Widgets` | Keyboard, Control Center button, Live Activity |
| `windows` | Windows app (Electron, TypeScript) |
| `AppStore` | Listing text and screenshots |
| `docs` | Website and support page, published to GitHub Pages |
| `scripts` | Icon, Mac packaging, provisioning profiles, App Store listing |

Internal names such as `NovaVoiceCore`, the bundle IDs and the data folder keep the app's original name.
Changing the bundle IDs or data folder would lose the App Store record and people's saved history.

## Build and test

Requires Xcode 27 and XcodeGen. Apps target macOS 26 and iOS 26.

```bash
cp .env.example .env                           # Fill in, for the release scripts only
xcodegen generate
(cd Packages/NovaVoiceCore && swift test)      # Rule, hotkey and pipeline tests
scripts/package_mac.sh                         # Signed, notarized dist/LahLah-Voice-mac.dmg
```

`package_mac.sh` signs with the team's Developer ID certificate, picked by its SHA-1 (`MAC_SIGN_ID` overrides
it), and stops if Apple doesn't notarize the DMG.

### Release

```bash
scripts/package_mac.sh                         # dist/LahLah-Voice-mac.dmg and dist/appcast.xml
gh run download <run id> -R alfredang/LahLahVoice -n LahLah-Voice-windows -D dist/windows   # from the green "Windows app" run of this commit
gh release create vX.Y.Z dist/LahLah-Voice-mac.dmg dist/appcast.xml dist/windows/LahLah-Voice-windows.exe dist/windows/latest.yml --latest --title "…" --notes "…"
```

Installed apps read `appcast.xml` (Mac, [Sparkle](https://sparkle-project.org)) and `latest.yml` (Windows,
electron-updater) from the latest release. **Always publish all four files together**, or the other computer's app
finds no updates. Raise the Mac version **and build number** in `project.yml` and `version` in
`windows/package.json`. The key that signs Mac updates is kept
outside this repository, in `~/.config/tertiary/updates/` on the release Mac (one key for the Mac apps, one for LahLah Video and LahLah Drama). Never commit or print them. Without the key, installed apps refuse every later update, so keep a backup.

Measure intent handling, using Apple Intelligence if it's turned on:

```bash
cd Packages/NovaVoiceCore
swift run novavoice-eval                       # Intent test cases
say -o /tmp/a.aiff "Um, the meeting is Tuesday, no wait, Wednesday."
swift run novavoice-eval --file /tmp/a.aiff    # Real speech recognition, then the pipeline
swift run novavoice-eval --text "…" --style clear --note "I teach group theory"
```

To measure an open model, add `--model mlx-community/Qwen3.5-4B-MLX-4bit`. MLX needs its Metal
shaders, which `swift run` doesn't build, so build with Xcode instead (once:
`xcodebuild -downloadComponent MetalToolchain`):

```bash
xcodebuild -scheme novavoice-eval -destination 'platform=macOS' -configuration Release \
  -derivedDataPath /tmp/dd-eval -skipMacroValidation build
/tmp/dd-eval/Build/Products/Release/novavoice-eval --model mlx-community/Qwen3.5-4B-MLX-4bit
```

On the 13 intent cases, Apple Intelligence, Qwen3.5 2B and Qwen3.5 4B all pass. Ministral 3 3B
failed three, so it isn't offered.

The iOS Simulator can't run speech recognition, and it can't run the Apple Intelligence model while
the Mac's Apple Intelligence setting is off. Test the full keyboard flow on a real iPhone:
a debug build launched with `-NVEvalKeyboard a.wav` plays clips from its Documents folder to its own
keyboard and prints what was written.

## Known limits

- English words inside Mandarin speech are kept, but Apple's Mandarin recogniser sometimes mishears
  them. Languages that share an alphabet, such as English and Malay, can't be mixed in one dictation.
  Every extra language adds a recogniser, so three is the limit.
- Very short phrases (one or two words) can be heard in the wrong language. The main language
  wins close calls.
- Note taking records the microphone only. It doesn't capture system audio from calls.
- Understanding intent needs Apple Intelligence (iPhone 15 Pro or later, an iPad with an M1 or A17 Pro chip or later, or an Apple silicon Mac).
  Other devices get the rule-based cleanup, which is English-focused.
- iOS can rate-limit the on-device model for apps in the background. With Qwen as the fallback the
  open model takes over; without it, dictation uses the rules.

## Privacy and terms

No account, no server, no analytics. Choosing an open model downloads it once from Hugging Face;
nothing you say is sent. See the
[privacy policy](https://www.tertiaryinfotech.com/privacy) and
[terms of service](https://www.tertiaryinfotech.com/terms).

© 2026 Tertiary Infotech Academy Pte Ltd
