# Measuring latency

Hyperglide can write one line of timings per interaction (a held shortcut, a ⌘D utterance, a typed request), so a change can be compared before and after on real use, release builds included. It is off by default.

```bash
defaults write app.hyperglide.mac perfLogEnabled -bool YES   # on; no restart needed, applies from the next interaction
defaults delete app.hyperglide.mac perfLogEnabled            # off
scripts/perf-summary.py                                 # median and p95 of every field, per route
scripts/perf-summary.py --version 0.3.1 --mode ptt      # or --route, --model, --effort, --outcome, --commitReason, --since 2026-12-18
```

The file is `~/Library/Caches/Hyperglide/perf-metrics.jsonl`, readable only by you. At 5 MB it becomes `perf-metrics.1.jsonl` (replacing the previous one) and a new one starts. It holds numbers and fixed labels only: never what you said, a prompt, a reply, a window title or an app name. Lines are written on a background queue.

With the flag on, the same stages are `OSSignposter` intervals (subsystem `app.hyperglide`, category `perf`): record Hyperglide with the os_signpost instrument.

## Fields

A field is missing when that path has no such stage. Times are milliseconds. *End of input* is the key release, the end of the utterance, or the submit of typed text.

| Field | Meaning |
|---|---|
| `kind` | `interaction`, or `event` for a voice model load or switch outside one |
| `mode` | `ptt`, `conversation` (⌘D) or `text` |
| `route` | `local` (Hyperglide's own commands), `instant` (`InstantCommands`) or `llm` |
| `outcome` | `done`, `error`, `stopped`, `steered` (a new instruction replaced it) or `refused` (busy) |
| `model`, `effort`, `version`, `ts`, `id`, `v` | labels; `v` is the format's version |
| `transcript` | whose text was used: `parakeetV3`, `best` (Cohere) or `apple` (also after a fallback) |
| `textChars` | length of the request |
| `holdElapsedMs`, `micRunningMs`, `audioFirstSampleMs`, `audioFirstBufferMs`, `hotkeyUpMs` | since the shortcut went down (⌘D: since listening was asked for) |
| `audioFirstSampleMs` | when the first sound that is kept was recorded: **what is said before this is lost** |
| `audioFirstBufferMs` | when that sound reached Hyperglide. An `AVAudioEngine` tap hands over at least 100 ms at a time, so this is about 100 ms later, and nothing is lost in between |
| `micStartMs` | all of `SpeechListener.start`. `recognizerSetupMs` (Apple Speech only) and `engineStartMs` are inside it, except that a hold with a ready local model starts the engine when the key goes down: then this is only what was left to wait for after the threshold |
| `engineQueueMs`, `engineCreateMs`, `engineInputMs`, `engineDeviceMs`, `engineTapMs`, `enginePrepareMs`, `engineRunMs` | the parts of `engineStartMs`, in order: waiting for the last microphone to close (a hold only), the engine object, its input node, choosing the microphone, reading its format and installing the tap, `prepare()`, and `start()`, the only one that starts the hardware |
| `micStopMs` | closing the audio engine (push-to-talk: in the background, while the model decodes) |
| `commitWaitMs` | ⌘D: from the last voiced audio to the commit |
| `commitReason` | ⌘D, a label: `silence` (automatic, 0.6 s of quiet), `conjunction` (automatic, 1.2 s because the sentence broke off at a word like "i") or `fixedPause` (no new words for the set pause: the fixed setting, no ready local model, or a room too noisy to tell quiet) |
| `asrDecodeMs` | waiting for the on-device model, up to its deadline. Missing after `silence` and `conjunction`: the text was decoded during the quiet |
| `transcriptReadyMs` | end of input → the final text |
| `localCommandParseMs`, `instantParseMs` | matching the request against the two grammars |
| `perceptionMs` | the look that went out with the first message |
| `perceptionAxReadMs`, `perceptionAxWalkMs` | its parts: the app's windows, then the element tree |
| `perceptionScreenshotMs`, `jpegEncodeMs` | its screenshot, with the encoding inside it. It may run alongside the walk, so the parts can add up to more than `perceptionMs` |
| `noteCaptureMs` | reading the screen, selection or clipboard for a note |
| `sendToFirstThinkingMs`, `sendToFirstTextMs`, `thinkingMs` | message sent → first thinking, → first text, and between them. Thinking is seen on the Claude Code path only |
| `firstTextToFirstVisibleSayMs` | first text of a turn → the first words of a `say` in the bar (shown while its line is still being written) |
| `inputEndToFirstVisibleSayMs` | end of input → the first reply you can read |
| `turnMs`, `turns`, `allTurnsMs` | the first turn, how many there were, and their sum |
| `durationMs`, `apiDurationMs`, `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens` | what the model backend reported for the first turn |
| `totalMs` | end of input → finished, including any confirmation or pause |
| `voiceModelLoadMs`, `voiceModelSwitchMs` | loading and warming up a speech model; picking another one → ready |

Latency fields describe the **first** turn of a task. Nothing is written for a tap on the shortcut, a cancelled hold, a capture without speech, or an Astra clip.

## Adding a stage

`PerfTrace` (`Sources/GlideCore/PerfTrace.swift`) knows which interaction a stage belongs to, so most code needs two lines:

```swift
let span = PerfTrace.begin(.jpegEncode)
defer { PerfTrace.end(span) }

PerfTrace.mark(.audioFirstBuffer)   // a moment; the first one counts
```

Add a case to `Stage` (its field is `<name>Ms`) or to `Mark`, and the field to the table above.
