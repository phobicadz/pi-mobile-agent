# AGENTS.md — Pi Mobile Agent

A Flutter web app + Node backend that drives a `pi --mode rpc` child process over
WebSocket. The backend serves the built web bundle and the WebSocket from the **same
port (3000)**, so a phone or laptop on the LAN just opens `http://<host>:3000`.

## This machine is the deployment target

`ubuntu-mancave` (this box, `192.168.2.1` / `desktop.mancave`) **is** where the app
runs. Do not SSH to deploy — build and restart here.

```bash
./deploy/install-service.sh            # build backend + web bundle, install unit, restart
./deploy/install-service.sh --no-web   # backend only, skip the Flutter build
```

The script is idempotent and safe to re-run after every change. It needs no sudo
(systemd **user** unit + `loginctl enable-linger`).

## Commands

| Task | Command |
| --- | --- |
| Build + deploy everything | `./deploy/install-service.sh` |
| Backend only | `cd backend && npm install --include=dev && npm run build` |
| Backend dev server (watch) | `cd backend && npm run dev` (tsx, port 3000) |
| Frontend only | `cd frontend && ~/flutter/bin/flutter pub get && ~/flutter/bin/flutter build web` |
| Frontend analyze / test | `cd frontend && ~/flutter/bin/flutter analyze` · `flutter test` |
| Backend tests | no test script — `backend/package.json` has only `dev`, `build`, `start`. Check a backend change against a throwaway instance (`PORT=3999 node dist/index.js`) over a WebSocket, so the live service is not touched |
| Service status / logs | `systemctl --user status pi-mobile-agent` · `journalctl --user -u pi-mobile-agent -n 100 --no-pager` |
| Restart / stop | `systemctl --user restart\|stop pi-mobile-agent` |
| Health check | `curl http://localhost:3000/health` → `{"status":"ok","pi_connected":true,...}` |
| App | `http://192.168.2.1:3000` |

**Flutter is not on PATH in non-interactive shells.** It lives at `~/flutter/bin/flutter`;
the deploy script finds it itself, but a hand-run `flutter` command needs the full path.
`npm run build` must be run with devDependencies present (`tsc` is one).

## Architecture

```
backend/src/index.ts        Express + WebSocket server; owns currentCwd, spawns `pi --mode rpc`,
                            relays every Pi event to all connected clients
backend/src/pi-rpc-client.ts  RPC protocol wrapper over the pi child's stdio
backend/src/session-store.ts  Reads Pi's on-disk session history, cached per file (list_sessions, sessionCwdOf)
backend/src/fs-browser.ts     Directory/file browsing for the app's folder picker
backend/src/github-repos.ts   Listing the user's GitHub repos + cloning one, through the gh CLI
frontend/lib/main.dart        Entry; resolves the WebSocket URL (web: same host that served the page)
frontend/lib/services/pi_service.dart   WebSocket client, command send + event/state streams
frontend/lib/providers/pi_view_model.dart  All app state (ChangeNotifier)
frontend/lib/models/pi_models.dart      Wire types (PiState, PiMessage, PiModel, PiUsage, …)
frontend/lib/screens/home_screen.dart   The shell: four places (Chat, Edits, Files, Sessions) as tabs or panes
frontend/lib/widgets/                 chat_list, chat_bubble, composer, edits_pane, file_browser, sessions_pane,
                                    settings_drawer, pane_header, resizable_panes, diff_block, model_selector, context_meter,
                                    github_clone_dialog, image_viewer
frontend/lib/utils/canvas_layout.dart   Where the canvas goes on a phone's screen, and what the keyboard covers of it
frontend/lib/utils/tool_step.dart       What a tool call is: shell / edit / patch, the files it names, its one-line form
frontend/lib/utils/session_edits.dart   The files Pi changed in this conversation, read out of its calls
frontend/lib/utils/chat_palette.dart    The chat's colours, read off the active theme + colour scheme
frontend/lib/utils/code_theme.dart      Which syntax palette the code is coloured with, on the ThemeData
frontend/lib/utils/editor_palettes.dart The editor themes' surfaces *and* their syntax palettes
frontend/lib/utils/markdown_tables.dart Splitting a reply at its tables, and the width each column asks for
frontend/lib/utils/dracula_scheme.dart  Dracula's palette, authored rather than seeded
frontend/lib/providers/appearance_controller.dart  Theme mode, colour scheme, text sizes (ChangeNotifier)
```

Adding a command end-to-end: `pi-rpc-client.ts` method → `case` in `index.ts` →
method in `pi_service.dart` → `PiViewModel` → widget. See `DEVELOPMENT.md`. A command
Pi does not carry (`set_notifications`) starts at the `case` in `index.ts` instead.

## Non-obvious constraints (read before editing)

- **Pi's cwd is fixed at spawn time.** There is no RPC `set_cwd`. Changing the working
  directory means **respawning the Pi child process** in the new directory. `currentCwd`
  is mutable; `piProcessCwd` is where the running child was actually spawned — keep them
  distinct so a resume follows Pi instead of guessing.
- **Pi's RPC `get_state` has no cwd.** The backend injects `cwd`, `cwdDisplay` (shrinkHome)
  and `gitBranch` into every state response. Anything the app shows about the
  directory has to come from those injected fields. `sessionName` is the other way round:
  Pi reports it and the backend passes it through untouched — it is absent when the session
  has no name, which is the app's signal to show nothing.
- **Sessions are persisted** (no `--no-session`) so `/resume` can reload them. Resuming
  re-enters the directory recorded in the session file.
- **Session files are read asynchronously, and each one once.** `listPiSessions` serves the
  session list *and* the "recent" folders in every `list_files` / `list_dir`, over an archive
  of hundreds of files and megabytes. It orders them by `stat`, opens only as many as the list
  has room for, and keeps each summary until the file's mtime or size changes (315 files:
  790ms with the event loop blocked throughout, now 5ms once read). Don't put a `readFileSync`
  back on that path: this process relays Pi's events, and a blocked loop is a frozen chat.
- **A clone is a child process, not a Pi command.** `list_repos` / `clone_repo` (the
  file browser's "Clone from GitHub") are handled in `index.ts` through
  `github-repos.ts`, which shells out to the **GitHub CLI** — the only thing on this box
  that authenticates to a private repository, so the app never holds a token. `run()` there
  is an async `spawn`, never `spawnSync`: this same process relays Pi's events to every open
  browser, and a blocked event loop is a frozen chat on every phone while one directory is
  being copied. It clones into **the directory the browser is showing**, not `currentCwd`
  (the two differ as soon as you browse elsewhere); a name that already exists there is
  refused rather than cloned alongside it; a failed clone removes what it half-wrote so the
  retry is not blocked by it; and the Flutter side waits six minutes to the backend's five so
  the backend's reason is what comes back rather than a client-side "Command timeout".
- **`PI_PROVIDER` / `PI_MODEL` are unset in the unit on purpose** — Pi uses its own
  configured provider/model. Set them only to override.
- **The web build needs no `--dart-define`**: it connects to the host that served the
  page. Native builds do need `SERVER_URL`.
- **A session name is an appended entry, never an edited header.** Pi's format is a
  `session_info` record hanging off the last entry, so renaming appends one and the
  *last* one in the file wins — including a nameless one, which is how Pi clears a
  name. Editing the header instead would leave the old name winning, and appending to
  the file the live Pi is itself appending to is how a half-written line gets into a
  session: rename the live one through RPC `set_session_name`, and only touch files
  nobody has open directly.
- **`pi --print` reads the prompt from stdin**, which is how a title request gets its
  conversation without putting it in an argument. Wrap what you pipe in delimiters (the
  backend uses `<conversation>…</conversation>`): a bare block of text on stdin reads to
  a model as something to answer rather than something to name.
- **The "agent finished" notification is not the app's.** It is sent by the
  `notify-completion` extension in the `pi-setup` Pi package
  (`~/.pi/agent/git/github.com/phobicadz/pi-setup/extensions/`), on `agent_settled`,
  from inside the Pi child process. The app's switch reaches it through a file both
  sides can read: `~/.pi/agent/pi-mobile-notifications.json` (`PI_NOTIFY_PREFS` to move
  it), written by `backend/src/notification-prefs.ts` and read by the extension at notify
  time — so it is **one setting for every device and every Pi session on this box**, not a
  per-browser preference. Missing or unreadable means on. Editing that extension only
  takes effect after a service restart: Pi loads extensions when it starts.
- **A compaction is a line in the transcript, not a reply.** Pi's `compaction_start` /
  `compaction_end` events were already relayed to every client and dropped by `_handleEvent`'s
  `default:`. They are now rendered: `PiCompaction` (models) is read off the live frame
  (`reason`, `result.summary`, `tokensBefore`, `estimatedTokensAfter`, `aborted`, `errorMessage`),
  `ChatBubble._buildCompactionCard` draws it as a full-width card on the tool-card surface, and
  `ActivityKind.compacting` is what the busy line says while Pi is doing it. Its `role` is
  **`system`**, not `assistant`: `_appendTool` attaches a tool call to the last *assistant*
  message, and a tool call that arrives after a compaction belongs to the reply, not to the line.
  Only the live event is modelled — Pi's stored `compaction` entry has no reason and no
  `estimatedTokensAfter`, and RPC `get_messages` (the only history command the app has) does not
  return it at all, so **a resumed conversation still shows none of its own compactions**.
  `get_entries` ("includes pre-compaction history and abandoned branches") is the command that
  would close that gap; it is not implemented in the backend.
- **A tool result can carry an image, and the app draws it.** `ToolResultMessage.content`
  is text blocks *and* image blocks, and the app reads the two halves separately:
  `_resultText` for the text (which is what the model is shown) and `_imagesOfResult` for
  the images, into `PiTool.images`. Only the final `tool_execution_end` frame is read — a
  `partialResult` is a progress report, and content taken from it would show a half-written
  result and then be replaced. The same content array is what a stored `toolResult` message
  holds, so a resumed conversation shows the pictures it had. In the card the image comes
  *before* the `output` label: a tool that returns a picture returns the thing that was asked
  for, and the text beside it is the note on it (a `codemode` script's output ends with the
  path the image was saved to). `ChatBubble._signatureOf` hashes tool images for the same
  reason it hashes the palette, and a one-line step keeps the image — it folds away a
  call's mechanics, not what it produced.
- **An image file is read as base64, not as text.** `fs-browser.ts` sniffs the magic bytes
  (PNG, JPEG, GIF, WebP, BMP) *before* the text sniff — the same rule `looksLikeText` follows,
  and the reason a photo used to arrive as a wall of latin1 boxes under an icon that said it
  was a picture. Such a file comes back as `mimeType` + `base64Data` with `content: ""` (a
  2 MB photo carried as text too is a 2 MB string nobody renders), and `FileViewer` draws it
  on **the dialog's own surface** with an `InteractiveViewer`: a code theme is a set of colours
  chosen against one background and an image has its own, so the code surface is the wrong one
  here — that is the opposite decision from the one `file_viewer.dart` records for *code*, and
  both are deliberate. Line references and text size are not offered for a picture; SVG stays
  text on purpose, because a drawing's source is readable and its bytes are not.

- **A picture in the chat opens full screen, and the thumbnail that opens it is a widget, not a method.**
  `openChatImage` (`widgets/image_viewer.dart`) is a `Dialog.fullscreen` around an `InteractiveViewer`:
  the dialog this replaced capped the picture at 900×700, which on a phone is not the larger version of a
  160px thumbnail that tapping one was asking for. Its backdrop is the dialog's own surface
  (`Dialog.fullscreen` → `colorScheme.surface`) for the same reason `file_viewer.dart` keeps its own — an
  image has colours of its own and a chat palette is not one. A close control is part of the dialog
  because a full-screen dialog *covers* the modal barrier, so there is no outside left to tap; Escape
  still works, because `ModalRoute` answers `DismissIntent`. And **a cached bubble body cannot hold a
  build-time `BuildContext`**: `_ImageThumbnail` is a widget so that its own `build` hands the tap the
  context that is on screen, since the body a bubble is drawn with may have been built the last time that
  message was on screen — a closure written by `ChatBubble.build` would open the dialog on a defunct
  element (`showDialog` asserts `This BuildContext is no longer valid`, and only in debug). That rule is
  already followed twice over: `_LinkBuilder._handleLinkTap` takes no context at all, `_copyMessage`
  asks whether it still has one. `test/image_fullscreen_test.dart` measures the dialog against the screen
  it was opened on, at a phone and a desktop width, and re-mounts a cached bubble before tapping it.
- **Port 3000 is unauthenticated LAN HTTP.** Don't expose it beyond the LAN without a
  reverse proxy with auth/WSS.

## Gotchas hit before

- **`Icons.git_commit` and `Icons.source_branch` do not exist** in the Flutter version
  pinned here (3.47.7 stable). `Icons.merge_type` and `Icons.folder_open` do. A bad
  `Icons.*` name only fails at the web compile step, with `Error: Member not found:`.
- **There is no app bar.** The app is four places — `Place.chat`, `edits`, `files`, `sessions` — and each pane carries its own `PaneHeader`, because on a wide window three of them are on screen at once. Below 900px they are tabs (`NavigationBar`); from 900px the chat stays and one side pane stands beside it (Sessions / Files / Edits); from `ResponsiveSizes.threePaneMinWidth` (1240px) the edits get a pane of their own. Test a layout change at all three: `test/workspace_test.dart` uses 390, 1000 and 1440.
  - **Each place owns its facts.** The chat's header has the session name and the model; the directory is in Files, the branch in Edits. A session with no name is called by its directory, which is a true thing about it rather than a placeholder.
  - **A pane is mounted the first time it is visited, and kept.** Each asks the backend for something on mount, so mounting all four at start would be three requests nobody made; `_visited` in `home_screen.dart` is that rule. On a wide window the side pane also waits for the first state, so the conversation is asked for before the list of the others. What a sheet got for free by being reopened — fresh contents — a kept pane gets from its `active` flag: false → true reloads it.
  - `FileBrowser` is keyed by the working directory, so changing that *replaces* it while its own `setWorkingDirectory` is still waiting. Anything it does afterwards has to be captured before the `await`.
  - `SessionsPane` sits beside a live chat, so it can go stale. It refreshes when the live session's path or name changes, or once when a new one first ends a run — not on every state update. That refresh is `refreshSessions()`, not `loadSessions()`: the second one clears `error`, and a background refresh must not wipe a message someone is reading.
  - **The panes beside the chat are dragged to size** (`ResizablePanes`). A stored width is a wish: `ResponsiveSizes.paneWidths` fits it to the window it is opened in and always leaves the chat `chatPaneMinWidth`, and the wish is what stays stored, so a wider window gets it back. The panes are handed in already built, which is what makes a drag a relayout and not a rebuild of the conversation — keep the width out of `HomeScreen`'s own state. The edits' bar is on the *left* of its pane, so its sign is the other way round. Any pane has to fit 180px: `test/resizable_panes_test.dart` drags each there and looks for an overflow.
  - **The tab bar gets a `MediaQuery` of its own** so it can dip 12px into the home-indicator band. That bypasses the `Scaffold` stripping the *top* inset from it, so it has to be zeroed by hand — without that the bar is 44px too tall on a notched phone and nowhere else.
- **On iOS, measure the canvas; never assume its height.** The engine changed it: on an installed app Flutter 3.47 draws the screen less the status bar (879 of 926), 3.50 draws all of it *and* reports safe areas of its own, which the web never used to. Placing a 3.50 canvas by the 3.47 rule hung everything 47px low, so the prompt was typed behind the keyboard. `layOutCanvas` takes the canvas height as an input and `withBrowserInsets` *replaces* Flutter's insets rather than adding to them; `test/canvas_layout_test.dart` runs both heights. This matters because this box dual-boots and its two systems have built with different Flutters (`flutter --version` before blaming the code).
  - Flutter's `viewInsets` is the height of the keyboard, not how much of the canvas it covers. Those differ whenever the canvas does not start at the top of what is visible, including when iOS slides the page up under the keyboard — which fires `scroll` on `visualViewport` and no `resize`, so Flutter never hears of it.
  - No desktop browser shows any of this. To reproduce it without a phone, give Chromium an iPhone's `navigator.platform`, a `documentElement.clientHeight` 47 short of `innerHeight`, and a `visualViewport` you can shrink. The real numbers from a phone are in the `client_metrics` log lines.
- **A run is one reply but many messages.** Pi sends a message per step, and `ChatList._entriesOf` draws consecutive ones as one bubble by telling each `ChatBubble` whether it `joinsPrevious` / `joinsNext`. They stay one list item each on purpose: merging them would lay out a hundred-step run whole whenever any of it scrolled into view, and would miss the body cache every time the last step changed. A compaction or a local note ends a run. Two boxes of one colour meeting at a fractional pixel show a hairline, which is what the 1px `boxShadow` on a joined segment is for.
- **The busy line outlives the message.** Pi finishes a message *before* the tool it calls runs, so nothing is streaming for the length of a build. `ChatList._busyBetweenMessages` keeps a status segment on the end of the run until it is over.
- **The Edits list comes from Pi's calls, and has to survive trimming.** The view model keeps 100 messages and every step is one, so `_trimMessages` moves the edit calls it drops into `_trimmedEdits`; read `PiViewModel.editCalls`, never `messages`. Files a *command* changed are not in it and the pane says so. Counts are lines that changed (an LCS), not lines quoted: an `edit` carries its context in both halves. The same file named by a relative and an absolute path is one file (`relativeTo`).
- **Don't put `Expanded`/`Flexible` inside a `Tooltip`'s child.** The widget a
  `Tooltip` keeps in place is laid out with no width constraint of its own, so a
  flex child inside that Row throws `RenderFlex children have non-zero flex but
  incoming width constraints are unbounded`. Put the flex in the outer Row and the
  `Tooltip` inside it, wrapping the `Text` directly. Only visible when the branch
  data is actually present, so a test that supplies a `gitBranch` is what catches it.
- `flutter build web` prints a harmless `Expected to find fonts for ... cupertino_icons`
  warning and a wasm dry-run notice. Success is the final `✓ Built build/web`.
- `systemctl --user …` from a non-login shell may need `XDG_RUNTIME_DIR`; the service
  itself is fine — verify with `systemctl --user is-active pi-mobile-agent`.
- A `PiViewModel` field that a pane reads must be exposed through the ViewModel and
  fed from `piService.stateUpdates`, not read from a widget-local state. Read it with
  `context.select`: the view model notifies for every streamed token.
- **When you are driving this repo *from* the app, you are the service's child process.**
  The tree is `systemd → node dist/index.js → pi → your tool calls`, so
  `systemctl --user restart pi-mobile-agent` stops the node process, which stops the Pi
  running you, which ends the tool call with `SIGTERM` (exit 143). The restart still
  succeeds — it just outlives the command that asked for it.
- **App chrome reads its colours from `ColorScheme` tokens; a hardcoded `Colors.*` in a widget is a bug the moment another scheme is chosen.** It looked like the theme was half-applied twice now: first in the chat bubbles, then in the model picker (a `grey.shade300` box, `redAccent`, `grey.shade600`) and the composer's hairline. The exceptions are deliberate and few: tool-output green, the connection dot's green/red, the context meter's amber, and the code-highlight theme in the file viewer — those are signals or a code theme, not styling. A dropdown *menu* already follows the theme (`Theme.canvasColor` is `colorScheme.surface` under Material 3); it is the control around it that needs the tokens.
- **In `utils/code_highlight.dart`, `shell` is registered as the `bash` grammar.** The shipped `shell` grammar is a *session* grammar: it colours what follows a `$ ` prompt and treats the rest as output, so a script on disk, a ```bash fence, or the command in a tool call comes out with no colour at all. Same class of fix as the corrected `xml` grammar already in that file.
- **A tool call's arguments are rendered as arguments** (`ChatBubble._buildToolArgs`): one per line, monospace, parameter name as a label, and a shell command — recognised by `isShellTool` in `utils/tool_step.dart` — gets the syntax colouring. They used to be one `key: value, key: value` line in the reply's proportional text, which is why a command read as prose. The result gets the same label treatment (`_toolLabel`, “output”): an unlabelled block under a command is just more text in the card.
- **An `edit` is rendered as a diff, in the language of the file it edits.** The `edits` list is unpacked into one block per half (`_diffBlocks`), removed before added, because `[{oldText: <4 lines>, newText: <5 lines>}]` is the shape of an edit rather than the edit. The language comes from the *path* argument (`languageForPath`, `isProsePath` → `plaintext` for a document) — never from the text, which is how a shell command gets coloured by a Dart grammar. The two halves are told apart by more than their labels: `ChatPalette.diffAdded` / `diffRemoved` on the label and as a 3px bar that *is* the block's left edge (`_diffRadius`: square against the bar, rounded away from it), and `addedBlock` / `removedBlock` — the code surface with the signal blended into it at 14% / 8%, faintly because a tint strong enough to be a swatch is a tint the code theme's token colours stop working on. Those two colours are fixed like the tool-output green: a `+`/`-` that changes with the user's colour preference stops meaning anything. A `Row` with `CrossAxisAlignment.stretch` inside a `Column` is asked for a height it is never given, which is why the bar is a border on a wrapper.
- **Every block of code *in a reply* takes the theme's surfaces (`ChatPalette.codeBackground` / `codeForeground`)** — a fenced block, a tool call's command, a tool's output. They used to take the code theme's fixed grey, which is the same colour in every scheme, so a reply ended up in two palettes: a Dracula bubble holding an atom-one-dark block. Recess the block *toward the page* at either brightness, which is a different token per theme (`surfaceContainer` in dark, `surfaceContainerLowest` in light) — the same direction in both sits proud of its card at one brightness and sunk into it at the other. `CodeTheme.codeSurface` is the one place that direction is written down; ask it rather than picking the token again.
- **Whichever surface the code is on owns the colour of the text between the tokens.** On the app's surface that is the app's text (`colorScheme.onSurface`), so a path or a subcommand a grammar leaves alone reads as text. On a code theme's *own* background — which is what the file viewer paints — it is that theme's own foreground, because a code theme is a set of colours for one surface and not for any surface. `CodeTheme.foregroundFor(codeBackground, appText:)` decides which, and it is the answer to a question every caller used to answer differently.
- **The file viewer keeps the code theme's own surface, on purpose.** Its token colours were chosen against that background, and painting them on the app's background is what once made the colouring look wrong — differently in light and in dark. That reasoning is recorded in `file_viewer.dart`; don't "unify" it with the chat without re-checking it. It costs nothing when the code theme *is* the app's palette: the theme's surface and the app's are then the same colour.
- **`CodeTheme` (`utils/code_theme.dart`) is a `ThemeExtension`, and it is how picking Solarized colours strings in Solarized green.** It rides on the `ThemeData` `main.dart` builds, because every widget that draws code already has a theme and none of them has the colour scheme — a code theme threaded through eight constructors is one that gets forgotten in the ninth. `CodeTheme.following(scheme, brightness)` derives the syntax palette from `EditorPalette.syntax` (an `EditorSyntax`: comment / keyword / string / number / title / variable / type / tag hues, which is what a theme publishes); `CodeTheme.of(theme)` is what every renderer asks, and a theme without the extension gets the app default rather than nothing. Two rules a new theme has to keep:
  - **A token colour is only legible relative to the block it is drawn on.** `mapFor(codeBackground)` re-derives the map per surface and raises each token to ≥4.0:1 *in lightness only* (hue preserved, asserted in `test/code_theme_test.dart`) — which is why Atom One Light's green, 3.2:1 on a Material light surface, stops being an invisible grey. The one exception is the default theme on its own background: `fixedMap` is the stock `flutter_highlight` map, unchanged, which is what "the app default is the app default" has to mean before anything else.
  - **A seeded scheme, and a dark-only theme in light mode, has no syntax palette to follow** and gets the default. Deriving one from a Material seed hue would be the app inventing a theme and naming it after a scheme that only ever asked for a hue. `AppColorScheme.authoredAt(brightness)` is the question both `schemeFor` and `CodeTheme.following` ask.
- **Theme ids belong in every cache key that holds rendered code.** A span tree has its token colours baked into it as literally as a rendered bubble does, so `highlightedSpans` takes a `themeId` and `ChatPalette` carries `codeThemeId` into `cacheKey`. A cache keyed on source, language and brightness will happily hand back another theme's colours after the scheme changes, which is the bug the bubble cache already had.
- **A tool call's long text is folded at 12 lines behind a count** (`widgets/diff_block.dart`, `_previewLines`). A `write` of a 400-line file made a card taller than the phone, and the question a card answers is *what changed, roughly* — which is in the first few lines. The number is in the control before the tap (`show all 20 lines` → `show the first 12 lines`), because how much you are about to open is what you want to know before you agree to opening it. Folding keeps the bar, the tint and the language: a preview is not a reason to stop colouring a diff half as the file it is.
- **An editing tool's result is plain text, not a code block** (`_buildToolResult`, `isEditTool` — by name *and* by shape: any call carrying an edit pair). “Successfully replaced 2 block(s).” used to be drawn as highlighted code because `_looksLikeCode` matched the `k(` in `block(s)`. A command's output keeps the code block, the syntax colours and the output green — it *is* content. A failed edit (`^Error` / `^Failed`) is the one status line that is not quiet.
- **Text in a tool card that is not the card's content** — a path, an offset, a status line — uses `ChatPalette.toolText`, which is `legibleOn(onSurfaceVariant, toolCard)`: the quiet token nudged toward the far end of the card until it clears 4.5:1, and no further. `onSurfaceVariant` is *quiet*, not *legible* — under Dracula it is 3.07:1 on the tool card, which is why the path looked washed out. Where the token already clears 4.5 (every light scheme, most dark ones) `toolText` *is* the token, unchanged. `contrastOn` / `legibleOn` are public in `chat_palette.dart`; use them instead of trusting that a Material token is readable on a surface you picked yourself. Every `_toolLabel` in a card uses it — a caller that means a *signal* (a diff half's green or red) passes `color:`.
- **A colour is raised for the surface it is *drawn on*, and a Material token is only guaranteed on the surface it was generated for.** `primary` is legible on the page and on `primaryContainer`'s *text*, not on `primaryContainer` itself; `tertiary` is raised against the bubble it seeds from, not against a tool card. That is how four schemes shipped with the Pi accent at 3.8–4.4:1 on a tool card, the "You" header at 2.3:1 (Nord) on its own bubble, and links at 3.7:1 on a reply — every one a pair the palette test never named because it measured the token on its *own* surface. `ChatPalette` now carries the per-surface answers: `accentOnCard`, `linkOnCard`, `linkOnBubble`, `userHeader` (`onPrimaryContainer` — M3 already publishes the right colour for text on that container), `cardText` and `cardBorder`. The same rule reads the other way for a *hairline*: `outlineVariant` is meant for the page, and under Dracula it *is* the tool card's colour, so a border drawn with it is 1.00:1 — literally invisible. `cardBorder` is `legibleOn(outlineVariant, toolCard, target: 1.5)`: enough to see an edge, not to read as text.
- **A card's content is not its chrome.** A compaction summary is drawn in `cardText` (the page's text colour measured on the card) while the label, reason and token counts stay `toolText`. Rendering the hundred-line document in the quiet label colour is what made its headings read as UI.
- **The span cache keys on the surface its token map was derived for.** `CodeTheme.mapFor` re-derives token colours per background, so `highlightedSpans` takes `background` in its key alongside `themeId` — the chat's code block (`ChatPalette.codeBackground`) and the file viewer's own surface (`code.fixedBackground`) share a theme id, and without the surface whichever was built first won, which is exactly the illegibility `mapFor` exists to prevent. `themeId` has no default: a caller that does not name its theme would silently join the default theme's bucket.
- **A new colour scheme is a case in `AppColorScheme`, not a `ThemeData` edit.** The seeded ones (`blue`…`red`) are just a case. An editor theme is a case *plus* an `EditorPalette` in `utils/editor_palettes.dart` — the theme's own background, text, comment grey, primary/tertiary/error accents, and its `raised` step where the theme publishes one. The **surface scale is derived, never invented**: a step from the background toward the page, and one step toward the text. Themes publish a background and a current-line colour, not a five-step Material scale, and a hex invented to fill that gap and then called “the theme's colour” is a claim the file cannot keep. The tonal *spacing* (containers, `on*` pairs) still comes from `ColorScheme.fromSeed` seeded on the palette's own accent. `utils/dracula_scheme.dart` stays hand-authored — it predates this, its tests name its constants, and its surface steps are Dracula's own published ones.
- **`legibleOn` / `contrastOn` (in `utils/chat_palette.dart`) are how a palette is checked, not guessed.** An accent too dim for the surface it is drawn on is raised in *lightness* only — a lerp toward black or white scales a colour's channels without changing which dominates, so the hue is untouched, and a test asserts that (a raised accent is the same theme; a *replaced* accent is a different theme with the old name). `EditorPalette` applies it to primary/tertiary/error/muted; `Dracula` applies it to its red (`#FF5555` on its own bubble is 3.75:1). `test/editor_palettes_test.dart` runs the whole chat palette — reply text, your text, the Pi accent, the quiet text in a card, code on its block, both halves of a diff — at ≥4.5:1 for **every** scheme at **both** brightnesses, plus the two roles ≥45° of hue apart and a card a visible step off its bubble. Adding a theme without earning those is how a palette gets shipped that is unreadable on a phone.
- **A dark-only theme in light mode is generated from its own hue, and says so.** `AppColorScheme.isDarkOnly` drives the picker's note; `schemeFor` authors a palette only where one exists at that brightness. Solarized, Atom One and GitHub ship light halves; Dracula, Nord, Catppuccin, Tokyo Night and Monokai do not, and pretending otherwise means painting a light mode with dark surfaces. `main.dart` asks the choice how it is built at each brightness (`schemeFor`), so a seed-based scheme is one enum case plus a colour, and an authored palette like Dracula is one enum case plus a file like `utils/dracula_scheme.dart`. A scheme that only exists at one brightness has to say so in the picker (`note`) — a swatch cannot admit that a palette is dark-only.
- **The chat's colours come from `utils/chat_palette.dart`, not from literals in `chat_bubble.dart`.** They were hardcoded hex before, which meant a chosen colour scheme changed the bar and left the chat blue. Keep new chat colours as `ColorScheme` token *pairs* (`primaryContainer`/`onPrimaryContainer`, `onSurface` on a `surfaceContainer*`) — those are the combinations Material 3 generates to be legible on each other at either brightness for any seed, which is what the literals were imitating. Tool *results* stay green on purpose: that one is a signal, not a style.
- **`_BubbleBodyCache` keys on the whole palette** (`ChatPalette.cacheKey`), not just brightness. A cached bubble body is a finished subtree with literal colours in it, so a key that misses the colour scheme hands every message in the chat back in the colours it was drawn with before the change — the same trap the text size already had to avoid.
- **A tool call is one line that opens on tap** (`_ToolStepLine`): `Edited git_status_chip.dart +2 −2`. The line can afford to be one line because everything else — arguments, diff, output — is a tap away; it replaced a compact view that hid those with no way back to them short of a setting. `AppearanceController.compactChat` is that setting now, called *Steps as lines* / *Steps in full* in the app, and it is **on by default**.
  - **A failed call says so on the line.** Whether it worked is what a person scanning a run is checking, and it used to take a three-line preview of the output to answer. `PiTool.isError` is Pi's own flag, off `tool_execution_end` and off a stored `toolResult`; `toolFailed` falls back to the text for an editing tool, whose result is one status line.
  - The verb comes from the call (`describeStep`). `write` says *Wrote*, not *Created*: it replaces a whole file and does not report whether there was one. A tool the app has no verb for is called what Pi calls it.
  - A shell call is never asked *which file did it touch*: what a build changes is not knowable from its arguments, and a line that guessed would be inventing the thing it is supposed to report. A patch does name its files, inside its own text (`patchFileLine`).
  - An image a tool returned stays on screen under the line. The line folds away a call's mechanics, not what it produced.
  - Its text is `ChatPalette.fileLine`, its counts `addedOnBubble` / `removedOnBubble`: the quiet token and the two diff colours measured against the *bubble*, since there is no card under them. Dracula's red is 4.25:1 there unraised.
  - An opened step is keyed by its call id, so it stays open while the reply around it streams, and its row is kept, so it is still open when scrolled back to.
  - The busy line keeps its icon and its token counters and says `working` instead of the command, which is on the step line above it.
- **A markdown table in a reply is measured, not squeezed.** `utils/markdown_tables.dart` splits the reply at its tables, asks each column how wide its own text needs (`tableColumnWidths`), and gives every column *that* width (`MeasuredColumnWidths`) — sideways if the table does not fit, as a code block already does. Two things were each tried without the other and both were wrong: sharing the bubble equally gave six columns of 73px and a six-row table 1489px tall, and measuring the total but sharing *that* equally gave a column of ticks half the table while the sentences beside it wrapped. Don't "unify" this back into one MarkdownBody over the whole reply.
  - A column is measured as **one** text with a line per cell. Shaping text is what a table costs, and each separate piece has a price before its first letter; cell by cell it was paid twice, and again on every token of a reply that went on after its table. The answer is remembered per table for that reason.
  - Measure in the style the cell is *drawn* in, all of it. Leaving out the theme's letter spacing — a quarter of a pixel — wrapped the last word of every long cell.
  - The splitter mirrors the parser's own block rules rather than pattern-matching pipes: a table needs a blank line before it, is not inside a fence, and is not indented under a list item (that one belongs to the bullet, and lifting it out would render it beside the list). A run of blank lines between two blocks is a gap, not a block, so it joins the block it follows instead of becoming an empty MarkdownBody.
  - `tableCellsPadding` is 10/6 rather than the library's 16/8. Measured on the same table: 2485px tall, then 1625px. The library's own numbers are for a document page, not a chat bubble on a phone.
  - `|` is in `_looksLikeMarkdown` because a reply whose only markup is a table *is* markup. It used to render as a wall of pipes.
  - In a test run no font family resolves to a real font, so "a code cell is measured as code" is asserted with two styles whose *metrics* differ, not by naming a monospace face.
- **A chat row is kept once it is laid out, and laid out before it is scrolled to** (`_KeptRow`, `ChatListState._prepare`). What dropped frames on a phone was never the scrolling: it was laying out a whole reply in the one frame it came into range, 60–130ms with a table in it at 4× CPU throttle, and again every time it was scrolled back to. Measured over real sessions, frames past 16ms went from 19 to 3 on the way up and from 18 to 1 on the way back. What holds it together:
  - **The list has to be handed the same widget to know nothing changed.** `_itemOf` remembers each row and what it was built from; anything a row is drawn from belongs in that record. `ListView`'s own wrappers are switched off because they are new every time and hide this. Rows are found by message (`findChildIndexCallback`), since trimming moves them all up one.
  - **A font arriving undoes the layout of every row**, kept ones included, and the first ✅ in a conversation sends for one. That is why `systemFonts` prepares them again; without it the rows were ready and then quietly were not.
  - **A row out of sight does not follow the theme.** Keeping a hundred rows in step with a fade froze the page for 2.5s. A shelved row keeps the theme it was drawn with (`InheritedTheme.capture`), says it is behind, and catches up a couple at a time, or as soon as it is within two screens. So nothing inside a bubble may reach *past* its row for a colour.
  - Rows with images are not kept: they hold them decoded at full size, and iOS closes a page that uses too much memory.
  - Preparing stops while Pi is running or a finger is down, and has to finish: `test/kept_rows_test.dart` checks that no frame is left scheduled.
  - To measure: `flutter build web --profile`, Chromium with an iPhone's `platform` and 4× throttle, and time the `requestAnimationFrame` callbacks. Run old and new alternately — the noise between runs is larger than most changes.
- **A view mode is a constructor argument and a cache-key component, never a `context.watch` inside a bubble.**
  `AppearanceController.compactChat` → `HomeScreen` → `ChatList.compact` → `ChatBubble.compact`, exactly the path `fontScale` takes, for the same reason: a bubble that read the setting for itself would not be part of the signature its cached body is stored under, and toggling the setting would leave every message in the shape it had before. Adding a mode to `ChatBubble` means adding it to `_signatureOf` in the same change.
- **A viewing choice lives in `AppearanceController` and the browser store; an agent-wide setting does not.** Theme mode, colour scheme, both text sizes and how steps are drawn are per device (`pi-mobile-agent.compactChat` in localStorage, `loadCompactChat`/`saveCompactChat`). The notifications switch is the opposite case — it silences an extension running inside the Pi child process — so the backend owns it and every device shares it. Put a new setting on the right side of that line.
- **The settings have more than one `Switch`**, so `find.byType(Switch)` is not a control — it is whichever row the list built first, and a tap on it moves the wrong setting. Use `menuSwitch(title)` from `test/support/app_menu.dart`, which scopes to the row by its title. The titles are state-dependent wording, so a caller names the state it expects and a row that failed to change when pressed is simply not found.
- **A frontend-only change needs no restart.** The backend serves `frontend/build/web`
  from disk with `no-store` on `index.html`, so `flutter build web` is live on the next
  page load. Restart only for a backend change. When in doubt, compare
  `curl -s localhost:3000/main.dart.js | grep -c <a-string-only-the-new-code-has>`
  against the same count in `frontend/build/web/main.dart.js` — they must match.

## Style

- TypeScript ESM (`"type": "module"`), Node 18+ (22 on this box). `tsc` → `backend/dist`.
- Dart: follow the existing file-comment style — this codebase explains *why* in comments,
  not just *what*. Match that when touching `home_screen.dart`, `pi_view_model.dart`, etc.
- Keep tool/UI behaviour independent where a non-interactive mode could hit it.
- Don't add a dependency without a real need; the frontend deliberately keeps the tree small.

## Repo docs

`README.md` (overview) · `DEPLOYMENT.md` (service install, unit config, current host) ·
`DEVELOPMENT.md` (dev workflow, adding a command) · `API_REFERENCE.md` (WebSocket protocol) ·
`PROJECT_STRUCTURE.md` · `QUICKSTART.md` · `CHECKLIST.md`. Several `*_SUMMARY.md` files are
dated change notes, not current docs — don't treat them as authoritative.

## Definition of done

For any change: build it (`./deploy/install-service.sh`), confirm
`curl localhost:3000/health` is ok, and push to `main` (`https://github.com/phobicadz/pi-mobile-agent`).
Restart the service only when a **backend** file changed — and see the child-process note
above before doing that from inside the app.
