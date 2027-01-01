# DictationApp

**Hold a key, speak, let go: your words are typed into any app on your Mac.**

A small macOS menu-bar app for fast, private dictation. It runs on your Mac by default, and
cloud models can handle **English mixed into Chinese**, which the built-in macOS dictation can't.

![Dictating: the recording bar starts a Bluetooth mic, goes live, and polishes the text, with History and Insights behind](docs/images/hero.gif)

## What it does

### The recording bar tells you what's happening

A small bar at the bottom of the screen shows a waveform and which mic is recording. Bluetooth
headsets take about a second to start: the bar shows the wait, then flashes **green** when you can
talk. **Yellow**: it moved to a mic that hears you better (your wired and built-in mics listen too),
with nothing lost. **Red**: no sound is coming in. Click ✓ to paste, ✕ or **Esc** to cancel.

![The recording bar: a Bluetooth mic starting, going live (green), moving to a better mic (yellow), no sound (red), then transcribing](docs/images/pill.gif)

### Command mode: say it, it runs

Press the Command & Enter button (a mouse button, a key like Right ⌥, or both) when you're not dictating, say what you want ("make the screen a bit
brighter", "声音小一点", "mute"), and press it again. A decision model picks one of your commands in
about 0.3 s and it runs; if nothing fits, nothing runs. "打开 Safari" opens an app you installed.
Commands are small Python scripts in a folder you can edit ([how](#commands)), or say "create
command" and what it should do, and one is written for you (about a second). History keeps a
Commands list with ↻ to run one again. Command mode is online: it needs your API key, whatever the
speech setup. The speech model is told the commands' words (and the open apps' names), so a short
command isn't misheard; press it twice to just press Return.

![Command mode: "声音小一点" runs volume −10; "open the pod bay doors" fits no command, so nothing runs](docs/images/commands.gif)

### Offline: your dictations stay on your Mac

The *Offline* mode runs Qwen3-ASR on your Mac's GPU: text about a second after you stop, no
network stalls, English, Chinese and both mixed. The model (2.5 GB) downloads once from Hugging
Face, with progress in Settings. Nothing you dictate is sent anywhere; the one thing that can send
what you say is command mode ([Privacy](#privacy)). Prefer the cloud? *Online* is about 0.5 s and
*Max Speed* faster still ([modes](#usage)), and you can add [your own](docs/custom-setups.md).

![Settings: picking Offline downloads the speech model, then it's ready](docs/images/on-device.gif)

### A space where it belongs

The text is pasted at your cursor in any app. When the cursor follows other text, a space goes in
first, but not after a space or line break, not before punctuation, and not between two Chinese
characters. Your clipboard is put back about a second later.

![Pasting: "Be there in 10." gets a space after "Running a bit late."; "开会吧。" after "我们明天" doesn't](docs/images/paste.gif)

### Learns from your corrections

When a dictation comes out wrong, click the pencil in History and type what you meant. With ten
corrections, one click tunes the cloud setups' polish prompt from them: a strong model rewrites it
three ways, your own polish model runs each, and the best becomes the next version. You see its
score on your corrections (cross-validated) and on a general test set before you keep it.

With cloud polish, starting a correction also asks a cloud model for a first draft (GPT-6.1 Sol Pro
by default); with polish on this Mac it starts as the app wrote it and sends nothing. Pick
another OpenRouter model with `DictationApp settings set correctionModel <model id>`. Thinking is
off for every model, or at the lowest effort for one that can't turn it off.

![Corrections: correct a few dictations, Learn writes a new polish prompt, and it's scored before you keep it](docs/images/learn.gif)

**Learn from my edits** (Settings › Vocabulary, off by default) saves you the pencil: when you fix a
dictation right after it's pasted, the pasted text as you left it waits in Corrections under
*Waiting for you*. **Accept** makes it a correction (with a "captured" badge; the Learn tile counts
"28 yours · 12 captured"), **Dismiss** drops it. Until you accept it, it trains nothing; its word
changes do count toward vocabulary, as a correction's would. Every captured edit waits for your
Accept, even where the judge (below) asks a model about it. The app reads the text box back where
the app says what's in it, and otherwise follows your keys, giving up at anything it can't follow
(a click, a shortcut, an input method). It stops at Return, when you switch box or app, at your
next dictation, after 30 s without a key, or after 2 minutes. Nothing waits on it: the paste and your keys go
through as before. Settings shows, per app, how many edits were watched, read back and given up.

### Vocabulary: names it keeps getting wrong

Add a term in the Vocabulary tab (or `DictationApp vocabulary add`), with what the app writes
instead: "GeForce Now", heard as "G Four Snow". From then on every dictation has it right: what it
hears is replaced with your term (in microseconds, so no wait), and AI polish is told your terms.
Learn tunes with them too. Settings › Vocabulary turns it off. It can also give your 20 most useful
terms (most replaced and most corrected) to the on-device speech model while you speak (*Hint the
on-device speech model*, off by default). On synthetic clips that cut term errors from 23% to 6%
with no harm elsewhere, but on 1 of 25 real recordings the model wrote the term list instead of
what was said (Nov 22). When it does that, the app notices (most of the transcript's comma-separated
pieces are your terms) and transcribes again without the hint, so its transcription takes about twice as long.
It adds a little wait to every dictation too (about +0.04 s with 10 terms, +0.17 s with 50).

![Vocabulary: you fix "G Four Snow" to "GeForce Now" twice, it shows up as 2 of 3, Add now makes it a term, and the next dictation has it right](docs/images/vocabulary.gif)

It also learns them from your corrections, with no model call. When the app is idle, each
correction is broken into word changes ("cloud" → "Claude"; a change with sentence punctuation
inside, like "file two" → "file. Two", is formatting and isn't counted, nor is one over 4 words a side,
a Chinese character counting as a word); a term you fixed in 3 different
dictations is added on its own, with what the app wrote as its "heard as" variants. A variant
that's an ordinary word in your other dictations ("two", "cloud") isn't added, so it's never
replaced where you meant it; once a term is in, a new way of mishearing it is added after 2
dictations. The tab's **Seen in your edits** shows terms on their way in ("2 of
3"), with **Add now** and dismiss; a dismissed term never comes back. With vocabulary off, nothing
is added. The count is a setting with no row: `DictationApp settings set vocabularyLearnAfter 5`.

On the cloud setups, *Learn from my edits* also asks a model about your fixes (the judge), which tells a misheard word from a
change of style or of mind. When the app is idle and 5 fixes wait (or one has waited 10 minutes, or
you open Vocabulary or Corrections), it asks a cloud model about each word change: Claude Sonnet
5.5, 10 fixes a request (`DictationApp settings set judgeModel <model id>` picks another). Nothing
in a dictation waits on it. It works on cloud setups only: on Offline (or any setup
that polishes on this Mac) it's unavailable, nothing is sent, and the rules above count your fixes
(Apple Intelligence got 37% of the bench's changes right, so it isn't used).

- Only changes it calls misheard go into vocabulary, and only ones the rules above allow (at most 4
  words a side, no sentence punctuation inside); while it's on, a change waits for its verdict.
  A fix it can't answer about after 3 tries is counted by the rules above.
- A captured edit keeps only its misheard and style changes and still waits for your Accept; with
  none kept, it's dismissed. (An earlier build could let a clear one train Learn without your
  Accept. Any it did stay as they are, among your corrections with a "captured" badge: the trash
  button takes one back out, and editing it makes it yours.)
- A correction you typed is labelled, never changed.

### Detailed analytics: where the wait went

Home shows words dictated, time saved and where a typical dictation's time goes, then your recent
dictations one by one: each line is the time, a bar of the
wait split into transcribing and polishing, and the wait. Hover a line for a card with the rest: how
long you spoke, each part's model, what the backup did, and any error. A line where a request failed
(a backup that's gone, a host error, polish that ran out of time) has a small red dot, and the Models
table counts each model's failures. A dictation that never became text (every speech model failed,
or the mic sent only silence) shows too; it's kept in `history-failed.json`, not in History, and
isn't counted in the waits.

![Detailed analytics: recent dictations' waits, and each model's typical and slowest times](docs/images/analytics.gif)

### And also

- **Works everywhere.** Hold **Fn** (or Right ⌘ / ⌥ / ⌃ / ⇧, or a mouse button), speak, let go.
- **Optional AI polish.** Removes filler words and fixes self-corrections ("Tuesday, no,
  Wednesday") without changing your meaning: Apple Intelligence on-device, DeepSeek in the cloud.
  Off by default (menu bar → AI polish). If it fails or takes over 6 s, you get your unpolished text.
- **Dictate and send.** Command & Enter, while dictating, stops, pastes and presses Return.
- **History**, grouped by day and searchable, kept only on your Mac for as long as you choose.
- **Few switches, sensible defaults.** Hold to talk or tap to toggle, apps where the hotkey is paused (e.g. games),
  launch at login, and [your own model setups](docs/custom-setups.md). Other audio is muted while you dictate.
  Every setting, including the ones with no row in Settings (`appearance`, `interactionSounds`,
  `muteWhileDictating`, `vocabularySpeechHint`), can be changed [from the command line](docs/command-line.md),
  e.g. by Hammerspoon when you unplug.

## Requirements

- macOS 26 or later on Apple silicon
- To build: Xcode 26 or later with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`)
- For the cloud setups: an [OpenRouter](https://openrouter.ai) API key
- For on-device AI polish: Apple Intelligence turned on

## Install

**Download:** get the latest `DictationApp-*.zip` from
[Releases](https://github.com/cyc115/dictation-app/releases), unzip it and move
`DictationApp.app` to `/Applications`. It's signed with a self-signed certificate, not an Apple
Developer ID, so macOS blocks it the first time: run
`xattr -dr com.apple.quarantine /Applications/DictationApp.app`, or open it once and then click
System Settings → Privacy & Security → **Open Anyway**. Releases are built for Apple silicon.

**Updates:** the app checks GitHub once a day for a newer release. A new one shows in the menu bar
menu (**Install Update…**) and Settings › Updates; it installs and relaunches when you say so, never
during a dictation. Updates are signed, and the app checks the signature before installing.

**Or build from source:**

```sh
git clone https://github.com/cyc115/dictation-app.git
cd dictation-app
./build.sh        # builds, installs to /Applications, and launches
```

`build.sh` signs the app with a self-signed certificate that it creates once and reuses, so macOS
keeps the app's permissions when you rebuild. Then grant two permissions:

1. **Microphone**: prompted at first launch.
2. **Accessibility**: System Settings → Privacy & Security → Accessibility → turn on DictationApp.
   This lets the app see the hotkey and paste text. Relaunch the app afterwards.

## Usage

| Action | How |
|---|---|
| Dictate | Hold **Fn**, speak, release (or the key / mouse button set in Settings → Shortcuts) |
| Paste now / cancel | Click ✓ / click ✕ or press **Esc** |
| Dictate and send | Command & Enter (mouse Button 6, or a key you set) while dictating: stops, pastes, presses Return |
| Run a command | Command & Enter when not dictating, speak, press it again |
| Toggle AI polish | Menu bar 🎙 → **AI polish** |
| Choose the mic | Menu bar 🎙 → **Microphone** (or Settings → Audio) |
| Insights | Menu bar 🎙 → **Insights…** |
| History | Menu bar 🎙 → **History…** (⌘Y) |
| Settings | Menu bar 🎙 → **Settings…** (⌘,) |

In **Settings → Model**, pick a mode (speech model + polish model):

| Mode | Speech | Polish | Notes |
|---|---|---|---|
| **Online** | Qwen3-ASR 1.7B, cloud | DeepSeek V4.1 Flash | Lowest memory and battery use; needs internet. Text in about 0.5 s. Handles mixed English/Chinese. |
| **Max Speed** | Cohere Transcribe 2 Nano, on your Mac | DeepSeek V4.1 Flash | Fastest (speech 0.23 s vs 0.62 s in the cloud; polish 0.22 s vs 0.99 s on-device); needs internet. Chinese goes to Qwen3-ASR on your Mac once downloaded (Nano listens while you speak, so a Chinese dictation waits for Qwen alone: 0.77 s). |
| **Offline** | Qwen3-ASR 1.7B, on your Mac | Apple Intelligence | Everything stays on your Mac; works without internet. Text in about 1 s. Handles mixed English/Chinese. |

With no internet (airplane mode, no Wi-Fi), a mode that needs it dictates with Offline until it's
back; the menu and Settings show "Online — using Offline (no internet)", and History records Offline.
Your choice stays as it is. Online keeps no speech model in memory.

Online sends audio to OpenRouter when you stop recording; Max Speed sends only the text, for polish. Your API key is stored in
`~/Library/Application Support/DictationApp/secrets.json`, readable only by your user account.
Online's Qwen runs only on PrimeIntellect (OpenRouter's other host for it, DeepInfra, stalls for
minutes at a time). If it hasn't answered after a couple of seconds, a backup model on another host
(Voxtral Mini, on Mistral) is asked too and the first answer is used (always on).

## Commands

Command mode has these built in:

| Command | Does | e.g. |
|---|---|---|
| `return` | presses Return in the front app | "send it" |
| `repeat` | does the last thing again: runs the last command, or types the last dictation again, whichever came later | "again" |
| `open` | opens an app in `/Applications`, `~/Applications` or `/System/Applications` | "打开 Safari" |
| `switch-app` | brings an app that's already open to the front; in a chat app (WeChat, Muse, Slack, …) it also puts the cursor in the message box | "switch to WeChat" |
| `brightness` | the display the pointer is on with [BetterDisplay](https://betterdisplay.pro) running, else the built-in one | "brightness to half" |
| `volume` | the sound volume, or mute | "声音小一点" |
| `media-control` | play/pause, next or previous track, as the keyboard's media keys do | "play music", "下一首" |
| `lock-screen` | locks the screen at once | "lock my screen" |
| `ask-muse` | sends what you ask to the Muse app in a new side chat: opens Muse, presses New side chat, pastes the request and sends it | "ask Muse to look up whether we can go for a movie tonight" |
| `open-website` | a well-known site, or any address or site you name (DuckDuckGo's first result) | "go to hacker news" |
| `create` | writes a new command | "create command, tile the window to the left half" |
| `fix` | opens a terminal window (Ghostty, else Terminal) running a [Claude Code](https://claude.com/claude-code) session that fixes a command, told what you said, the command's recent runs and its `errors.log` entries, so you can watch it work; a notification says what it changed. No command named: the last one that failed | "fix the volume command, turning it up doesn't work" |

Your own commands are the scripts in `~/Library/Application Support/DictationApp/Commands/`. The
**Commands** tab lists them and the built-ins, searchable from the toolbar and yours sorted by name
or last use, each with how it has gone (times used, its last run, why it failed); there you turn a
script off or on, delete it (asked first, then to the Trash) and open its folder or the error log.
Command mode is always on once it can decide (your API key, or Decider on this Mac). The folder is read afresh for every command, so a
new script works right away; one named like a built-in is skipped.

`create` ("create command, tile the window to the left half", "新建命令 现在几点") has DeepSeek V4.1
Flash write the script into the folder, ready next time; if one of your commands already does it,
it says which instead. The script isn't run when it's written. A script turned off moves to
`Commands/Disabled/`. A command that fails
(a script that exits non-zero or takes over 10 s) shows why in the pill and History, and stays on;
everything it printed (the whole traceback, not just the pill's line) goes in `Commands/errors.log`,
newest last, so a broken script can be fixed from it. `create`'s instructions have scripts print
the underlying error in full before their one-line reason.

A command is one Python file, run with `uv run --script <file> <choice>`, with what you said in
`$COMMAND_SAID` (for free text a choice can't hold: a website that isn't listed, something to
search for). Its docstring's first line says what it does, and the lines under `Choices:` list
what it can be told:

```python
"""Set the sound volume, or mute it.

Choices:
    +10: a bit louder
    -10: a bit quieter
    50: half
    mute: mute
"""
```

What it prints first is shown in the pill (“Volume 40%”); exiting with an error shows the last
line it wrote to stderr. The decision model, TypeSafe's Jev through OpenRouter's decisions API,
answers multiple-choice questions, so a command takes one of its listed choices rather than free
text. It sees what you said and each command's description and choices, never the scripts.
In Offline (chosen, or standing in when there's no internet) commands follow the mode: Perplexity's free
[Decider for Mac](https://docs.perplexity.ai/docs/decisions/decider-for-mac) decides them instead, on this Mac
(no key, no network; about 0.9 s a command, to Jev's 0.2 s); Settings › Commands then shows whether it's ready and links to the download.

## Privacy

- The mic is on **only** while you're dictating, never in the background.
- With Offline, your audio and dictations never leave your Mac: no polish, Corrections
  suggestion, Learn or judge call goes to the cloud. The exception is command mode, which you set up
  yourself: in Online and Max Speed it sends what you say as a command to a cloud model (in Offline,
  Decider decides it on this Mac; `create` always goes online, and `fix` opens a Claude Code
  session).
- Checking for updates (once a day, always on) fetches the latest release's
  appcast from GitHub, which sends nothing about you but your IP address and the app's version.
- Audio is thrown away once it's transcribed, unless you turn on *Keep recordings* (commands'
  go in `Recordings/Commands`). Those, and your history, stay in `~/Library/Application Support/DictationApp/`.
- History is kept for as long as you choose (Settings → *Keep history*), and **Clear All…**
  deletes it.
- Command mode sends what you said, and your commands' names, descriptions and choices (with your
  installed apps' names, for `open`, and the open ones', for `switch-app`), to OpenRouter to pick one; `create` also sends it to
  DeepSeek to write the script. `fix` runs Claude Code on this Mac, which sends what you said, the
  command's runs and errors, and the code it reads to Anthropic. Commands are saved beside your history, in `history-commands.json`.
- *Learn from my edits* (off by default) keeps only the pasted text and how you left it, on its
  History entry; never your keys or anything else in the text box. It doesn't watch password
  fields, apps where secure input is on, or the apps in *Pause in these apps*. On Offline it sends
  nothing anywhere; on the cloud setups it also asks the judge (next). Per-app counts (no text) are in `edit-watch.json`.
- On the cloud setups, *Learn from my edits* (off by default) also sends each fix (what the app wrote and what you
  changed it to: your corrections and captured edits) and your vocabulary's terms to OpenRouter on
  the cloud setups (whether or not AI polish is on). On Offline it sends nothing, and
  isn't asked of Apple Intelligence either. Text you type by hand never left
  the Mac before this, which is why it's off. The verdicts are kept with the fix in your history.
- Your vocabulary stays on this Mac, in `vocabulary.json`, with the terms seen in your corrections
  (each with what the app wrote and the ids of the dictations it was in). The word changes worked
  out from each correction are kept with it in your history. Its terms go where polish already goes:
  OpenRouter on the cloud setups, Apple Intelligence on-device. With cloud polish and an API key,
  Corrections' suggested text and Learn also send them to OpenRouter, as they do your corrections.
- A usage log (`Telemetry/events.jsonl`, at most 16 MB with its older half) records what you do, so
  settings and defaults can be tuned from data: each setting change, the mode, models and waits of
  each dictation, cancels and failures, which command ran, and how many words a fix changed. It holds
  no dictated text, no command words, no terms and no key, and nothing in it is ever sent.
  `DictationApp telemetry` sums it up (`--days 30`, `--json`); `tail` and `path` show the rest.
- Learning a prompt sends your corrections (the transcript, what the app wrote, what you wanted),
  including captured edits you accepted (and any an earlier build let train unreviewed), to the cloud
  models, like any cloud dictation. Learned prompts stay in
  `~/Library/Application Support/DictationApp/learned-prompts.json`.

## Troubleshooting

- **Nothing happens when I press the hotkey.** Accessibility isn't on yet. Turn it on, then
  relaunch the app.
- **Fn also opens the emoji picker or Apple Dictation.** System Settings → Keyboard → "Press 🌐
  key to" → Do Nothing, or pick a different hotkey.
- **"The on-device model is still downloading".** It downloads once (2.5 GB), when you first pick
  Offline or dictate with it; Settings → Model shows the progress. On power it then stays in
  memory (2.6 GB); on battery it's let go 30 minutes after your last dictation and reloads (about a
  second) while you speak the next one.
- **AI polish does nothing.** On-device polish needs Apple Intelligence. Cloud polish needs a
  valid API key. If polish fails, the unpolished text is pasted.
- **Text lands in the wrong app.** Click the text field you want first, then hold the hotkey.
- **A cloud dictation was slow or failed.** Every cloud request is in the system log: model, HTTP
  status, seconds, the API's error, when the backup was asked and why, and whose answer was used
  (never your words). A failure shows even when the other model answered, so a dead backup is easy
  to spot:

  ```sh
  log show --last 1d --info --predicate 'subsystem == "com.mikechen.DictationApp" AND category IN {"speech", "polish"}'
  ```

## Development

```sh
./test.sh                    # unit, UI, snapshot and performance-budget tests
./test.sh --live             # + the real cloud API, both cloud models (needs $OPENROUTER_API_KEY)
./test.sh --perf             # + launch time, idle CPU and memory of the installed app
./build.sh --keep-running    # install without interrupting a dictation; relaunches when idle
scripts/release.sh           # test, build and publish a GitHub release (--draft, --dry-run)
bench/suite.py latency run   # time from stop to text, per speech/polish model
bench/suite.py polish run    # polish quality on tricky dictations
```

- `Sources/DictationKit`: all app code, one folder per feature (`Dictation`, `Speech`, `Polish`, `Pill`,
  `History`, `Learn`, `Vocabulary`, `Commands`, …). `Sources/DictationApp`: the entry point.
  `Tests/DictationKitTests`: the tests.
- **UI tests** host the real SwiftUI views in an offscreen window and click through them using
  their accessibility identifiers.
- **Snapshot tests** compare rendered views with `Tests/DictationKitTests/__Snapshots__/`. After
  a deliberate UI change, run `RECORD_SNAPSHOTS=1 ./test.sh --filter SnapshotTests`, then
  `scripts/readme-gifs.py render` to rebuild the animations above (from the real pill and views,
  with fixture data; `list` shows the scenes).
- **Performance tests** fail when hot paths (audio processing, the recording bar, saving and
  loading history) go over their time budgets.
- **Benchmarks** in [`bench/`](bench/README.md) compare speech models, polish models and prompts
  on generated speech, your own recordings or your corrections.

Contributor and agent conventions are in [`AGENTS.md`](AGENTS.md).

## Uninstall

Delete `/Applications/DictationApp.app`, remove it from System Settings → Privacy & Security →
Accessibility and Microphone (and Speech Recognition, if an older version asked for it), and optionally delete
`~/Library/Application Support/DictationApp/`.
