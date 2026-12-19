# Changelog

All notable changes to Hyperglide, and to Glide before the fork took its own name, are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## 0.6.0 Preview 4 (build 18) - 2026-12-19

### Added

- ChatGPT sign-in for Codex from Hyperglide (`Settings` -> `AI` -> `Add provider` -> `Codex (ChatGPT sign-in)` -> `Configure` -> `Sign in with ChatGPT`). You finish in your browser, and the Codex CLI on the same Mac shares the session. The Codex CLI is still required, and `codex login` in Terminal still works.
- A confirmation before a ChatGPT sign-in replaces a Codex session that uses an API key or another account.
- A provider list in `Settings` -> `AI` with five groups for accounts, OpenCode, local models, API keys and custom servers. The command bar's model menu links to it with `+ Add provider…`.

### Changed

- Each provider has its own configuration page with its status, model and image support. Changes there are saved manually, and browsing providers doesn't change the active model.

### Known limitations

- The new Codex sign-in still needs a manual check on a separate profile before the stable 0.6.0.
- The full API key setup flow is still in development.

## 0.6.0 Preview 3 (build 17) - 2026-12-19

### Added

- Separate options to show the command bar and the Notes shelf in recordings and streams (`Settings` -> `Behavior` -> `Recording & streaming`). Both are off by default and reset when you quit Hyperglide.
- An option to skip AI setup.
- A Codex account status check. Browser sign-in for Codex is not included in this preview.

## 0.5.1 - 2026-12-19

### Added

- Full Polish and English UI localization (`Settings` -> `Behavior` -> `Interface language`), live menu-bar localization, and localized macOS permission descriptions.

### Fixed

- Aligned the Settings sidebar footer (`Licenses`/`Licencje`, `Autosave`/`Autozapis`, `Done`/`Gotowe` + `esc`) to the navigation icon and text columns, improved hit targets and baseline alignment, and stacked status and action into separate consistent rows when space is tight (including compact sidebar width).
- Polished the hybrid command bar talk disc shortcut label, keycap, and adaptive spacing.

## 0.5.0 - 2026-12-18

### Added

- In-app "Licencje" viewer displaying the bundled `LICENSE` and `THIRD_PARTY_NOTICES.md` from `Contents/Resources/`, accessible from both the menu-bar menu and the Settings sidebar.
- DMG release packager (`scripts/release_dmg.sh`) assembling signed `Hyperglide-<version>-arm64.dmg` images with an `Applications` symlink, `LICENSE`, `THIRD_PARTY_NOTICES.md`, `.sha256` checksum, and optional Apple notarization (`--notarize`).

### Changed

- Hyperglide now uses its own bundle identifier (`app.hyperglide.mac`), logging subsystem (`app.hyperglide`), Keychain service (`app.hyperglide.mac`), and data directories (`~/Library/Application Support/Hyperglide` and `~/Library/Caches/Hyperglide`) so it does not collide with an existing `Glide.app` installation. At first launch it migrates preferences from `app.glide.mac` (leaving the old domain untouched), copies API keys from the old Keychain service, and moves the `Application Support` (including voice models and notes) and `Caches` folders without overwriting existing data; the Freefall (`app.freefall.mac`) migration chain remains supported for direct upgrades. Because macOS ties privacy permissions and Login Items (`SMAppService`) to the bundle identifier, re-grant permissions and re-enable **Uruchamiaj przy starcie systemu** after upgrading.
- Updated OpenRouter attribution headers to `HTTP-Referer: https://github.com/Szewowsky/hyperglide` and `X-Title: Hyperglide`.
- `scripts/build_app.sh` now targets Apple Silicon (`--arch arm64`, verified with `lipo -archs`), requires Swift 6.2+, and signs builds with Hardened Runtime and `scripts/Hyperglide.entitlements`.
- Updated defaults for fresh installations (existing saved preferences keep precedence): default Claude model `sonnet`, `maxStepsPerTask` `80`, hybrid command bar enabled, and `Parakeet TDT v3` as the default speech model.

### Removed

- Removed the standalone React web demo (`demo/`, `package.json`, `vite.config.ts`, `tsconfig.json`, and related root tooling).

## 0.4.1 - 2026-12-18

### Added

- **Uruchamiaj przy starcie systemu** toggle in Settings → Behavior and checkmark item in the menu-bar menu, backed by macOS Login Items (`SMAppService.mainApp`) with live system status sync, Polish approval/error guidance, and background-only startup at login.

- A global shortcut for a conversation: **⌃⌥D** starts and ends it from any app, like ⌘D in the focused bar. The bar comes up without taking the keyboard, so you can go on typing where you are. Change it or turn it off in Settings > Shortcuts. If ⌃⌥D is already your Glide or Astra clip shortcut, that one keeps it and this one starts off. "Włącz rozmowę" and "zakończ rozmowę" do the same by voice.
- A latency log for comparing versions: with `defaults write app.glide.mac perfLogEnabled -bool YES`, each interaction writes one line of stage timings (no text) to `~/Library/Caches/Glide/perf-metrics.jsonl` and shows up as signposts in Instruments. `scripts/perf-summary.py` prints the median and p95 of each field. Off by default. See [docs/PERFORMANCE.md](docs/PERFORMANCE.md).
- Change lists: in the same window, a screen lists only the elements that changed since the last full list the model saw (`changed:`, `added:`, `removed: #ids`), instead of every element again. Element ids now stay the same from look to look while an element stays on screen. The full list still goes out for a new task or instruction, another window, after a failed or refused step, every 8 screens, when the change list would be more than 60% of the full list, and whenever the model might no longer see the earlier full list.
- Screenshots of a task in one window show only that window, at the same scale: the canvas becomes the front window (0,0 at its top-left corner), so clicks by coordinate still land exactly. A screen with a menu or popover over the window's edge keeps the whole display, and so does a screenshot the model asks for (`look screenshot`), which may need the Dock or a menu bar extra. Turn it off with `defaults write app.glide.mac cropScreenshotsToWindow -bool NO`.
- `--bench … --frames` measures both on a canned multi-step task (no real screen): message and screenshot sizes, and per-step latency and prompt tokens for each model.
- More accurate voice input. When a pause sends your words, Glide transcribes that audio again with Cohere Transcribe 2.0 Nano (Apache-2.0) on your Mac's Neural Engine, through [FluidAudio](https://github.com/FluidInference/FluidAudio), in its clean mode, which drops fillers and repeats. On the bundled test set (40 synthetic voice commands, Indian, US and UK English voices) its word error rate was 0% against 2% for Apple's recognizer, and 1.2% against 10.3% with noise added, at about 0.2 s per command on an M5. Apple's text is still sent when the model isn't ready, takes longer than 0.8 s, returns something implausible (repeated words or phrases, far too many or too few words), the utterance is longer than 35 s, or the language isn't one of the model's 14. Nothing leaves your Mac: the model is a one-time download of about 600 MB from Hugging Face to `~/Library/Application Support/Glide/Models`, and audio is only kept in memory (the last 35 s, while the microphone is on).
- Settings > Voice accuracy: Best (Cohere Transcribe on your Mac, the default) or Apple only, with the model's state ("Downloading voice model… 42%", "Preparing…", "Ready", or an error with Retry). People who use voice get the model downloaded, compiled for the Neural Engine and warmed up in the background at launch; otherwise it happens the first time they talk. Listening never waits for it.
- `--transcribe-bench <dir>` (debug builds): word error rate and per-clip time of Apple SpeechAnalyzer, Cohere Transcribe 2.0 Nano and, for comparison, Parakeet TDT v3 on recorded clips with reference transcripts, and with `--live` the app's own live path played in real time. It never uses the microphone.
- OpenCode provider: free models such as DeepSeek V4.1 Flash with no API key, through a local `opencode serve` process with an isolated agent: its one tool, `read`, must ask, and Glide rejects every request (OpenCode's free models refuse requests that offer no tools). Signed-in OpenCode providers (`github-copilot/<model>`) work too.
- Commands written as DeepSeek tool-call markup are read and run.
- Instant commands: "open Safari", "go to github.com", "new tab", "scroll down" and similar requests run without a model call (Settings > Run simple requests instantly).
- App notes: tips for common apps in what the model sees, plus your own in `AppNotes.json`.
- Progress checks: the model is told when its commands changed nothing, and a task that repeats the same commands without effect stops.
- Settings has a Done button, and Escape closes it.
- A redesigned command bar. At rest it is a small "Ask Glide" capsule at the top of the screen with a microphone button; it grows downward for typing, voice, work in progress, steering, confirmations, errors and the conversation. It follows the system's light or dark appearance and respects Reduce Motion.
- The bar can be dragged to the left, center or right of the top of the screen, and remembers where it was put.
- A red Stop button and the elapsed time while a task runs. The first Escape in the bar shows "Esc again to stop".
- A Stop Task item in the menu-bar menu, and a menu-bar icon that changes to a pointer with motion lines while a task runs.
- ⌘D in the command bar switches between voice and typing, keeping what was typed.
- A waveform of the microphone level while you talk, and spoken words shown dimmed until the task picks them up.
- Resting the pointer on the bar shows an X that minimizes it; a running task keeps going. A minimized bar comes back by itself only for a confirmation, an error that ended the task, or the final reply.
- Confirmations appear as a card with Cancel and Continue. Typing in the field below the card declines it and sends your words as a new instruction.
- Resting the pointer on a drawing shows an X that removes it. The agent's own clicks never do.
- The done check: a `done` after a click, Return or app launch is accepted only when the screen shows a change within about 1.5 seconds (and the opened app is in front). Screens with too few accessible elements to compare are not checked. The model is told once; a second refusal ends the task with "I'm not certain the last step worked."
- Sheets, dialogs, popovers and menus are recognized as layers: their controls are listed first and tagged `(in sheet)` and the like, and the screen shows the sheet's or dialog's text.
- Right before Return or Space, Glide checks what the key would press in the live app and asks first if that is a Send or Delete-style button.
- Retries for transient provider failures (dropped connections, HTTP 500, 502, 503, 504 and 529, overload errors, cut-off streams, and 429 when the provider asks for a wait of 3 seconds or less): up to two within 6 seconds, only before any text has arrived.
- "page up", "page down", and "again" or "more" after an instant scroll, as instant commands.
- `--panel-snapshot` renders every command bar state in light and dark appearance. A new `GlideUITests` test target covers the bar's logic.

### Changed

- The app is now called Hyperglide: `Hyperglide.app`, the command bar, menu, Settings, messages and permission prompts. Commands that name the app understand "Hyperglide", its usual Polish transcripts ("hajperglajd") and "Glide". The bundle id (`app.glide.mac`), the executable, the Swift modules, the settings and `~/Library/Application Support/Glide` keep their names, so nothing has to be moved or downloaded again. Move an older `Glide.app` to the Trash before opening the new one.
- A conversation (⌘D) can send your words after 0.6 s of real quiet instead of a pause counted from Apple's last word, which trails your voice. The local model transcribes during the quiet, so the text is ready when it ends. A sentence that breaks off at "i", "ale", "do" and the like waits 1.2 s. Opt in with **Settings → Voice → Koniec wypowiedzi (⌘D) → Automatycznie (cisza)**; the default stays **Stała pauza**, so a conversation behaves as before until you choose otherwise. In the automatic mode the pause length is kept as the limit in a noisy room or without a ready model. The latency log says what ended each utterance (`commitReason`).
- Push-to-talk starts recording when the shortcut goes down, so the first word isn't cut off, and uses a ready local model alone: a waveform while you hold, the text after you release. A tap erases that recording at once. A saved choice for **Przytrzymanie skrótu · transkrypcja bez Apple** stays as it is; turn it off for live words. Until the model is ready, Apple Speech takes over as before.
- Replies appear in the command bar from their first words, while the model is still writing them, instead of once the line is complete. A reply that follows commands in the same turn still waits until they have run.
- The screenshot's long edge is capped at the screenshot width, so a portrait display no longer gets a picture taller than wide.
- Live words come from Apple's SpeechAnalyzer and SpeechTranscriber on macOS 26 and later: on device, with no one-minute limit per recognition task, and a fresh analyzer for each utterance. Glide downloads the language's model through the system if it is missing (and uses the older recognizer until it is there). `SFSpeechRecognizer` is still used on macOS 14 and 15, when SpeechAnalyzer doesn't support the language, and if it fails mid-session.
- Building Glide needs Swift 6.0 (Xcode 16) or later, for FluidAudio; Swift 6.2 (Xcode 26) or later for the SpeechAnalyzer engine.
- Renamed Freefall to Glide. The app is now `Glide.app` with bundle id `app.glide.mac`, the Swift targets are `Glide` and `GlideCore`, the repository is `kendrekaran/glide`, and the debug key variables are `GLIDE_<PRESET>_API_KEY`. macOS treats it as a new app, so Screen Recording, Accessibility, Microphone and Speech Recognition have to be granted again (and the old Freefall entries can be removed in System Settings). At first launch Glide copies your settings (from `app.freefall.mac`), your API keys (from the Keychain service `app.freefall.mac` to `app.glide.mac`, which may ask once for Keychain access) and `~/Library/Application Support/Freefall` (moved to `Glide`; if a `Glide` folder already exists, only the files it lacks are moved). Nothing already set under the new name is overwritten, and the old settings and Keychain items are left in place.
- The risk gate also asks before OK or Yes in a warning dialog, Return or Space on a focused Send or Delete button, dragging onto the Trash, and typing destructive shell commands.
- Before a click, the target is checked again: a changed role, a label that became risky, or a covering window or dialog cancels the click.
- A failed command drops the rest of its batch, including lines still streaming, and the next screen lists what was skipped. A `done` in that turn is refused, and a task stops after three failing turns in a row that make no progress.
- Element ids that weren't on screen, `type` and `set` lines with an unclosed quote, and invalid lines after commands are refused before they run. Lines after `done` or `look` are ignored.
- A model-written `confirm` waives the risk gate's question only when it repeats the risky step's words, and covers a password-field prompt only when it mentions a password.
- In a sheet or dialog, the risk gate judges a button against that dialog's text instead of the whole screen.
- Clicks and `set` on a control that reads disabled are refused, after a short wait in case it is being enabled.
- Instant shortcuts depend on the app in front: "reload", "go back" and "go forward" run instantly only in browsers, tab shortcuts only in browsers, Finder and the terminals. In other apps those requests go to the model, so ⌘R is no longer pressed in Mail (Reply) or ⌘T in Mail (the Fonts panel).
- After a batch, the screen is looked at again while it still matches the old one (up to 1 s, 1.5 s after opening an app), so slow apps are not reported as unchanged. Fast apps cost nothing extra.
- Sparse screens are read in one pass together with their screenshot instead of two.
- A rejected `reasoning_effort` steps from none to minimal to low before the field is dropped, and the level is remembered across launches. Gemini 4 and Gemini 3 Flash models, which only work with thinking on, start at the lowest level they accept.
- Starting voice input also warms the provider connection.
- The model prompt: use only listed ids, a disabled control may be clicked right after the command that enables it, commands stay in English while typed text follows your language, and `wait` after `open` is rarely needed.
- Steers show in the command bar's conversation. Try Again repeats the original instruction without them.
- A confirmation is approved only by a click, or by Return on an empty field after the bar was focused and the card has been up for 0.4 seconds. The shortcut focuses the bar instead of hiding it while a confirmation waits.
- The finished state stays for a reading time based on the reply (8 to 30 seconds) and pauses while the bar is hovered or focused.

### Fixed

- The command bar cut its conversation, error messages included, down to a one-pixel sliver. Errors now show in full, with Try Again and Settings… buttons.
- Invisible characters (zero-width spaces, direction marks) in on-screen labels could hide a Send or Delete button from the risk gate. They are now removed.
- An approved `confirm` with unrelated text could cover a risky click that followed it (for example a `confirm "Open settings?"` before a click on "Delete account").
- After `open` gave up waiting for a slow app, the next `type` or `key` could land in the previous app. Keys now wait up to 500 ms for the opened app and are refused if another app is still in front. They are also refused while an unseen Gatekeeper or notification alert is in front.
- `set` could press ⌘A and type into a whole document or page when its click missed the field. It now refuses targets that can't take text and checks the focus before selecting.
- Opening a URL in the current tab could type it into a web page's field. It is now typed only when the address bar has the focus, and opens a new tab otherwise.
- The default Gemini preset paid for a rejected request on its first turn.

## 0.1.0 - 2026-12-15

First public release.

### Added

- Menu-bar app with a command bar (⌃⌥Space by default) for typed and spoken instructions.
- Real-time agent loop: observe the frontmost app, send it to the model, and run each command the moment its line arrives while the reply is still streaming.
- Line-based action language: `click`, `move`, `drag`, `scroll`, `type`, `set`, `key`, `open`, `wait`, `look`, `say`, `confirm`, `done`, and on-screen drawings (`circle`, `arrow`, `box`, `highlight`, `note`, `draw`, `clear`).
- Steering mid-task, double-Escape stop, and automatic pause when you use the mouse or keyboard.
- "Show me" answers with drawings on screen instead of clicks.
- Perception from the accessibility tree, with screenshots from a warm ScreenCaptureKit stream when the element list isn't enough.
- Voice input that sends at each short pause, and optional spoken replies.
- Model backends:
  - Claude Code CLI, using your Claude subscription, with a warm process and a standby.
  - Anthropic Messages API format: MiniMax, DeepSeek, Kimi (Moonshot), OpenRouter, Anthropic API and any other Anthropic-compatible endpoint.
  - OpenAI Chat Completions format: OpenAI, Google Gemini, Groq, LM Studio and any other OpenAI-compatible endpoint.
  - Ollama's native API for local models.
- Settings for the AI provider: API key, model, base URL, Refresh models and Test connection.
- Model menu in the command bar listing Claude Code models and configured API models.
- API keys stored in the macOS Keychain, never logged.
- Thinking turned off where providers allow it, with an automatic fallback for models that reject the setting.
- Safety layers: model-written `confirm`, a model-independent risk gate for send, buy and delete actions, approval for password fields and guarded shortcuts, password fields never read, and on-screen text treated as data.
- Debug modes: `--bench`, `--dry-run`, `--run-task` (one real task with confirmations declined and a 120 s timeout), `--list-models`, `--dump-screen`, `--panel-snapshot` and `--version`, with `--model <id>` and `--base-url <url>` options and `GLIDE_<PRESET>_API_KEY` key overrides.
- Unit tests for the core logic, with a stub HTTP server and a fake Claude Code CLI, so tests need no network or keys.
- Build and signing scripts, CI, and project documentation.
