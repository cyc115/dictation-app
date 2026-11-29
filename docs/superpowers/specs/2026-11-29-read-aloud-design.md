# Read Aloud: read my selection

Select text in any app, go into command mode, say "read this". The app cleans the text up for listening and reads it aloud, and a reader pill at the bottom of the screen controls playback. Every reading is saved for 7 days and can be replayed from the pill, by voice, or from a new Read Aloud tab.

- Design (pill states, sizes, motion): https://claude.ai/artifact/BawD5Fn5oowdpf4Rh3aNct (prototype board and states board; source in [read-aloud-design/](read-aloud-design/)). Where the canvas and this spec differ (it still says sentences, 1.5 s, and shows the reader pill in the dictation slot), **this spec wins**.
- Voice research: [docs/research/2026-11-29-read-aloud-tts.md](../../research/2026-11-29-read-aloud-tts.md)
- Listening test and streaming timings: https://claude.ai/artifact/6uZchC3gRvpwetre83tCFP

## Decisions (made with Mike, 2026-11-29)

| Topic | Decision |
|---|---|
| Trigger | Built-in command `read-aloud`, said in command mode ("read this", "read it to me", "朗读", "读一下") |
| Voice | Routed by language, per selection: any Chinese character → `google/gemini-3.8-flash-lite-tts` (voice `Kore`); otherwise `speechify/simba-3.5` (voice `beatrice_32`). Both go through OpenRouter `POST /api/v1/audio/speech`, `response_format: "pcm"` (24 kHz mono 16-bit, per the `Content-Type: audio/pcm;rate=24000;channels=1` header; read the rate from the header, don't assume it) |
| Requests | One per paragraph, not per sentence. Short paragraphs are joined, long ones split at sentence ends. The first chunk is small so audio starts fast |
| Skip | ⏮ / ⏭ move by chunk (paragraph). ⏮ more than 2 s into a chunk restarts it; otherwise it goes to the previous one. Caption counts chunks: "2 of 5" |
| End of reading | No finish message. The pill stays, at "Done · 5 of 5", ⏯ turns into replay. **The pill closes only when you press ✕** |
| Saved audio | Every reading (audio and cleaned text) saved for 7 days. Replays never call the API again |
| Replay | Built-in command `replay-reading` ("replay last reading", "replay the last text to speech", "重播"); also ⏯ at the end, and the Read Aloud tab |
| History | New main-window tab, Read Aloud: past readings, each with replay and delete |
| On / off | Built-in commands get the same on/off toggle scripts have (Commands tab). `read-aloud` and `replay-reading` ship off. The Read Aloud tab shows only while `read-aloud` is on or saved readings exist |
| Cleanup model | Default `deepseek/deepseek-v4.1-flash@Together,DeepInfra` (Cloud Flash's polish model), its own instructions file. A constant in `ReadAloudConfig` |
| Colour | Reader violet, `#B794FF`: bars, the edge at 80 % while playing, the progress line. One constant |
| Speed (Mike, Nov 29, after v1) | A speed chip in the pill, between the caption and ⏮: "1×". Each click goes to the next of 1, 1.1, 1.2, 1.3, 1.5, 1.7, 2, then back to 1. It changes the playing audio at once without changing pitch (`AVAudioUnitTimePitch` between the player node and the mixer), and applies to replays too. Saved in `AppSettings.readAloudSpeed` (UserDefaults, default 1), so it carries across readings and launches; no Settings UI |
| Cost and voice (Mike, Nov 29, after v1) | Each reading's details line in the Read Aloud tab names the voice that read it ("Simba 3.5 · beatrice" or "Gemini Flash-Lite · Kore", a display name per `ReadAloudConfig.Voice`, in place of today's "English"/"Chinese"; for an unknown saved model, the raw model id) and shows what it cost, to 4 decimals: "$0.0123". The cost is real where OpenRouter reports it: cleanup from the chat response's `usage.cost` (`OpenRouter.Usage`), and each voice chunk from `GET /api/v1/generation?id=<X-Generation-Id>`, looked up in the background after the chunk arrives (retried at 2, 5 and 15 s, since the record lags). A cost OpenRouter never reports is estimated (Simba: chars × $11.25/1M; Gemini: audio seconds × 25 tokens × $6/1M) and the total shows "~$0.0123". Saved per chunk in reading.json (`cleanupCost`, `voiceCost`, `estimated`). Replays call nothing and add nothing. Readings saved before this change show the estimate |

Measured (2026-11-29, bench key): Simba streams (first audio 0.32 s, 105 s of audio fully sent in 2.7 s). Gemini does not stream: a chunk arrives whole after generating at about 6× real time (60 Chinese chars → 2.9 s; 156 English chars → 2.4 s; 667 chars → 6.0 s), and reads every word at a steady pace. Gemini costs $0.55 per hour of audio (25 audio tokens/s at $6/1M, read from OpenRouter's generation record); Google has said it will double on 2027-01-01 (not confirmed for OpenRouter). Simba: $11.25/1M chars, about $0.60–0.70/h.

## How it works

```
"read this" → CommandMode → ReadAloud.start
  SelectionReader   front app's selected text (AX, else ⌘C with clipboard restored)
  ReadingChunker    paragraphs → chunks (first one small)
  for each chunk, in order, ahead of playback:
    SpeechCleaner   LLM clean (CleanForSpeech.txt); raw chunk on failure
    VoiceRouter     → OpenRouterVoice (Simba streams; Gemini whole)
    ReadingStore    write the chunk's audio as it arrives
  ReaderPlayer      AVAudioEngine plays chunks back to back, reports level and position
  ReaderPill        draws ReaderState / ReaderLook
```

Everything lives in a new feature folder, `Sources/DictationKit/ReadAloud/`, with its History view (the Read Aloud tab) next to the logic.

### Keep it small (Mike, 2026-11-29)

Simple, and easy to refactor later. The core dictation code changes as little as possible:

- **Outside `ReadAloud/` and `Commands/`:** only the hooks listed under "Changes outside ReadAloud/": about 30 lines in total. In the dictation path, only the one `onDictationStart` closure; nothing in speech, polish or audio. Nothing in `OverlayWindow` changes. The reader pill has its own small panel, using `PillLayout`'s sizes and `CircleButton`. Sharing a panel with the dictation pill is a later refactor, not part of this change.
- **No Settings section in v1:** models, voices, the cleanup model and the 7 days are constants in one file, `ReadAloudConfig.swift`.
- **One straight pipeline:** chunks are handled one at a time, in order, ahead of playback (clean → speak → save). Both voices generate several times faster than they play, so there's no need to run chunks in parallel.
- **Plain types and protocols:** the cleaner, the voice, the selection reader and the clock are protocols or closures, injected, so each piece can be swapped or rewritten alone.

### Pieces (one file each, each testable alone)

- **`SelectionReader`**: the selected text in the front app.
  1. AX: the focused element's `kAXSelectedTextAttribute`. Non-empty → done.
  2. Otherwise: save the pasteboard (all items, as `TextInjector` does), press ⌘C, wait for `changeCount` to move (poll 20 ms, up to 400 ms), read the string, restore the pasteboard. Pasteboard and key press are injected (tests use a private pasteboard, as `TextInjector.pasteboard`).
  - Empty → `CommandResult(ok: false, message: "Select some text first")`.
  - Over 20,000 characters: keep the first 20,000, cut at a paragraph or sentence end, and log that it was cut.
  - It logs which path it took (AX or ⌘C) and the character count, never the text, so Fable can prove it on the installed build in Chrome, Safari, a native app (Notes or Mail) and an Electron app (Slack or VS Code), and check the clipboard comes back intact. The builder can't drive those apps; unit tests cover the logic.
- **`ReadingChunker`** (pure): text → `[String]`.
  - Paragraphs split on newlines; bullets and blank lines dropped.
  - Target size per chunk: English 250–650 chars, Chinese 80–180 chars (count CJK characters as Chinese); Gemini was tested to read every word up to 667 English / 187 Chinese chars, so don't go above that. A shorter paragraph joins the next; a longer one splits at the last sentence end (`. ! ? 。！？`) before the limit, else at the limit.
  - First chunk: at most 2 sentences and at most 250 English / 80 Chinese chars, so the first request returns fast (Gemini's whole-chunk wait).
- **`SpeechCleaner`**: chunk → text to speak.
  - One `OpenRouter.chat` call per chunk, with `ReadAloud/CleanForSpeech.txt` and the reasoning-off rule. Instructions: keep the language and every sentence's meaning; never summarize or add. URL → "a link to <site name>" (github.com → "GitHub"). Drop IDs, hashes, tracking numbers. Units, symbols and abbreviations → spoken words ("~14 min" → "about fourteen minutes"). A code block → "a code snippet that <one short clause>". Markdown, emoji and table pipes are not read. Return only the text.
  - A cleanup failure or timeout (4 s) falls back to the raw chunk with URLs replaced by "a link" (one regex), so a URL is never read out. The reading never stops because cleanup failed.
- **`VoiceRouter`** (pure): selection → `(model, voice)`. Any CJK character anywhere in the selection → Gemini voice; else Simba. Decided once per reading, so the voice never changes mid-read.
- **`OpenRouterVoice`**: `func speak(_ text: String) -> AsyncThrowingStream<Data, Error>` of PCM.
  - Request built with `OpenRouter.post` to `/api/v1/audio/speech`; read with `URLSession.bytes(for:)` so Simba's streamed bytes play as they arrive (a new call beside `OpenRouter.send`, which buffers).
  - Read the sample rate from `Content-Type`.
  - Keep `X-Generation-Id` for the log.
  - Implausibly short audio (Gemini skipped a repeated passage in testing): fewer than 1 s of audio per 25 English / 7 Chinese chars → log it and retry the chunk once.
  - Behind a protocol (`ReadAloudVoice`) so tests fake it and another engine (Apple's voice, on-device Qwen3-TTS) can be added later.
- **`ReadingStore`**: `AppPaths.directory("Readings")/<uuid>/`.
  - Each reading: `reading.json` (date, front app name, the raw selection, the cleaned chunks, model, voice, per-chunk durations, generation ids) and `chunk-N.m4a` (AAC at the encoder's default bitrate, written as PCM arrives; don't force a bitrate, 96 kbps is refused for 24 kHz mono; 24 kHz PCM would be about 170 MB/hour).
  - Readings older than 7 days are deleted at launch and after each new reading.
  - A reading stopped part-way keeps what was generated; replaying it plays what's there. If the selection is still available, replay does not generate the rest.
  - Made once in `AppServices.live()` and handed in; tests use a temp folder.
- **`ReaderPlayer`**: one `AVAudioEngine` + `AVAudioPlayerNode`.
  - Schedules chunk buffers back to back.
  - Play/pause, seek to chunk N, current chunk and time.
  - A level tap (RMS → 0…1) for the bars.
  - A chunk not ready yet → state `buffering` (the sweep), resumes on arrival.
- **`ReaderState` + `ReaderLook`** (pure, injected clock, like `PillState`/`PillLook`): phases `preparing → playing ⇄ paused ⇄ buffering → done`; events `audioStarted`, `chunkChanged`, `pause`, `resume`, `bufferingStarted`, `finished`, `closed`; `look(at:)` gives width, bar levels/alphas, edge colour and width, caption, progress, button symbols. Reduce Motion: no sweep, no width animation.
- **`ReaderPill`**: draws it. Sizes from the design: preparing 116×40 (✕ + sweep); reading 252×40: ✕ · 13 bars over the caption · ⏮ ⏯ ⏭; 28 pt buttons; progress hairline along the bottom. Buttons are `CircleButton`s (no app activation).
- **`ReadAloud`**: the controller. `start(selection:)`, `replay(readingID?)`, `pause`, `resume`, `back`, `next`, `close`. One reading at a time: a new `start` or `replay` replaces the open one (its generation is cancelled, what was saved stays).
- **`ReadAloudConfig`**: the constants: both voices (model + voice), the cleanup model, chunk sizes, 7 days, the violet.
- **`ReadAloudView`** (the Read Aloud tab): newest first. Each row: date (`\.dateContext`), app, first line of the cleaned text, duration, voice (English/Chinese), ▶ replay (opens the pill), delete. Expand shows the cleaned text. Search like History.

### Changes outside ReadAloud/

- **Built-in toggles**: `Command` gains `defaultOn` (false for `read-aloud` and `replay-reading`, true for the rest). Turned-off built-ins are a set in `AppSettings` (injected `UserDefaults`). They drop out of everything: `Command.all` (so the decider, `fix`'s choices and the writer never see them) and `speechContext` (their `builtInWords` too). The Commands tab's built-in rows get the scripts' toggle.
- **Command hooks**: `SystemCommands.live` gains `read-aloud` and `replay-reading`, calling the injected `ReadAloud`. They return as soon as the reading has started; the usual result pill shows its short green message ("Reading", "Replaying") in the dictation slot as for any command, and failures show the red one. No change to `CommandResult`, `CommandRun` or `runCommand`.
- **Where the reader pill sits**: one row above the dictation pill's slot (its bottom edge 10 pt above the dictation pill's top), so the two never cover each other: the dictation pill, the processing pill and result messages keep their spot, and the reader pill never has to hide or come back.
- **Dictation while a pill is open**: `DictationController` gains one `onDictationStart` closure (set in `AppServices`; the controller knows nothing about reading). `ReadAloud` uses it to pause, since `OutputMuter` mutes the output anyway. The pill stays, paused; you resume it. A dictation that is itself `read-aloud` or `replay-reading` replaces the reading.
- **Relaunch when idle**: a reading that is playing counts as busy (`AppRelaunch`'s `isBusy`, set in `AppDelegate`), so a new build never cuts off audio. Paused or done does not count, so builds still apply. `ReadAloud` calls `relaunchIfIdle()` when playback pauses or ends. After a relaunch the pill is gone; the reading is in the Read Aloud tab and "replay last reading" brings it back.
- **`AppServices.live()`**: makes `ReadingStore` and `ReadAloud` and hands them in.
- **Main window**: `.readAloud` tab ("Read Aloud", `speaker.wave.2`) after Commands, shown only while `read-aloud` is on or readings exist.
- **`builtInWords`**: add "read this", "read it to me", "read aloud", "replay last reading", "朗读", "读一下", "重播".
- **`bench/built_in_commands.json`**: the two new commands, word for word (the test checks).
- **Logging**: `CloudLog` category `readaloud`. One line per cleanup call and per voice call: model, chars, first-byte time, total time, audio seconds, generation id, outcome. Never the text. Tests read the lines (`CloudLogTests` pattern).

## Errors

| Case | What you see |
|---|---|
| Nothing selected | Red pill "Select some text first" |
| No OpenRouter key | Red pill "Add your OpenRouter key in Settings to read aloud" |
| First voice call fails | Red pill "Couldn't reach the voice", details in `errors.log` via `CommandLog` |
| A later chunk fails | Retry once; if that also fails, the reading ends there, the pill shows "Done · 3 of 5" with "Stopped early" in the caption, and what was read stays saved |
| Cleanup fails | Raw chunk read anyway (logged) |
| Accessibility not granted | Red pill "Needs Accessibility permission to read the selection" |

## Testing (all in the same change)

- **Unit**:
  - `ReadingChunker`: English, Chinese, mixed, bullets, one huge paragraph, many tiny ones, first-chunk cap.
  - `VoiceRouter`.
  - `SpeechCleaner` with a fake chat: fallback on failure and timeout.
  - `SelectionReader` with fake AX and a private pasteboard: AX path, ⌘C path, clipboard restored, timeout, empty.
  - `ReadingStore` in a temp folder: write, list, 7-day prune, part-way reading.
  - `ReaderState`: every transition, back's 2 s rule, the end state.
  - Built-in toggles: turned-off commands missing from `Command.all`, `fix` choices and `speechContext`.
  - The `onDictationStart` hook pauses an open reading; a playing reading makes `isBusy` true, paused/done doesn't.
- **UI**:
  - `HostedView` + accessibility identifiers (`reader.close`, `reader.back`, `reader.toggle`, `reader.next`, `readAloud.row.replay`), driven with `click(_:)`.
  - Snapshots of each pill state (preparing, playing, paused, buffering, done), both `.png` and `.alt.png`.
  - Snapshots of the Read Aloud tab and the Commands tab with toggles.
  - Dates from `\.dateContext`.
- **Performance**: `assertFaster` budgets for the level tap (per buffer) and `ReaderState.look(at:)` + draw per frame, in `PerformanceTests.swift`.
- **Live** (`./test.sh --live`, through `ReadAloud.start` with an injected selection, not a helper):
  - One English and one Chinese paragraph through the real cleanup and both real voices. Logs time to first audio (cleanup included); fails only past 10 s.
  - Asserts the m4a files exist and their durations are plausible (the same chars-per-second rule as the retry).
  - Leaves the clips in a temp folder and prints the path so Mike can listen.
  - Real decider (Jev, and the local Decider when open): "read this", "read it to me", "朗读一下" → `read-aloud`; "replay last reading", "重播" → `replay-reading`; "repeat that" still → `repeat`.
  - The builder writes these but doesn't run them: live, paid and real-app passes are Fable's.

## Out of scope (v1)

- Apple voice or on-device Qwen3-TTS as a fallback or offline engine (the protocol leaves room).
- Word-level highlighting, a voice picker in the pill.
- A bench suite for the cleanup instructions (add one if the instructions get rewritten).
- A Settings › Read Aloud section (voices and models are constants in `ReadAloudConfig` for now).
- Sharing one panel between the dictation pill and the reader pill.
- Skipping cleanup for plain prose (a latency win if first audio feels slow).

## Build order

1. Built-in toggles (own commit, useful alone).
2. `SelectionReader`, proven in the four apps.
3. Chunker, cleaner, router, voice, store, player, state/look, pill, controller, command hooks.
4. Read Aloud tab.
5. Snapshots, perf budgets, live test; `./test.sh` and `./test.sh --live` green; README section and GIF only if Mike asks.
