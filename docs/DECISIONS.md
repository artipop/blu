# Decisions

A log of the decisions made: what was chosen, why and what follows from it. New entries go at the end.

## 2026-10-28

### D1. The project format is the new JSON `project.xcproj` (Xcode 27)
The project was created in Xcode 27 in the new format. The format's schema isn't documented anywhere; the keys were
found from `xcodebuild` errors and strings in `DevToolsCore`:
- folders are added as `{ "kind": "folder", "path": …, "target-membership": [ … ] }`: any file in `blu/` or
  `bluTests/` joins the target without editing the project;
- the test target: `"product-type": "bundle.unit-test"`, `TEST_HOST`/`BUNDLE_LOADER` point at `blu.app`;
- an SPM package: `"packages": [{ "kind": "remote", "repository": URL, "version": { "up-to-next-major-version": "X" } }]`;
- a package product in a target: `"package-product-members": [{ "package": "<package name>", "product-name": …,
  "build-phase": { "build-phase": "frameworks" } }]`.

### D2. Swift 6, MainActor by default
`SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` in the app and in the tests. Models, the router and
the adapters are explicitly marked `nonisolated` and `Sendable`, so they can be used from actors.

### D3. App Sandbox is off
The agents (Codex, Claude over ACP) run as child processes with the user's toolchain and the project's files. That
doesn't work in the sandbox; savoia is without it for the same reason. Picking the project folder doesn't count as
a sandbox (spec §12).

### D4. Storage is SQLiteData (GRDB), as in [Savoia](https://github.com/artipop/savoia)
Instead of a home-made wrapper over `sqlite3`, `pointfreeco/sqlite-data` is used. From day one the schema follows the
CloudKit rules: primary keys are UUIDs in TEXT with `NOT NULL ON CONFLICT REPLACE`, no `UNIQUE` on other columns,
`STRICT` tables, columns are only added. So turning sync on is configuration, not a migration.

The domain (`Project`, `AgentTask`, `Artifact`) doesn't depend on storage. Rows (`*Record`) and the mapping live in
`Persistence/`; the protocols `ProjectStore` / `TaskStore` face outward.

### D5. What syncs
Only what is the same on any Mac syncs:
- **`projects`**: name, color, aliases, agent type, settings, order. Handed to `SyncEngine`.
- **`project_locations`**: the folder path on *this* Mac. Doesn't sync; on another machine the path is meaningless.
- **`tasks`**, **`artifacts`**: carry agent session ids that are valid only on this machine. Don't sync.

A project that came from another Mac shows up without a folder; the folder is picked again.

### D6. Sync turns on only if the app is signed with an iCloud container
`CloudSync.makeEngine` reads the `com.apple.developer.icloud-container-identifiers` entitlement. Without it the app
works locally and the sync status shows the reason. Turning sync on needs a developer team, the iCloud (CloudKit)
capability with a container, and Background Modes → Remote notifications.

### D7. Agents in the first version go over ACP, sign-in through the system Terminal
The ACP client comes from savoia (`Savoia/ACP/`): JSON-RPC over stdio, `session/new` / `session/prompt` /
`session/cancel`, `session/request_permission`, `session/update`. One layer serves both Codex (`codex-acp`) and
Claude (`claude-agent-acp`). Authorization is the standard `codex login` / `claude` in the system Terminal (spec §4
allows that as a temporary mechanism). Third-party CLI tokens are never extracted.

The downside: ACP has no counterpart of `turn/steer`, so refinements go to the queue (`supportsSteering = false`).
ACP v2 has one (a prompt in any state), and blu uses it (D50).
A `codex app-server` adapter with steering is added separately when refinements mid-turn are needed. The
`AgentAdapter` interface supports both.

### D8. The mock agent is clearly marked
`MockAgentAdapter` goes through real states (start, progress, permission, result) but never touches files, and all
its messages start with `[mock]`. The words "delete / remove" in a task (and their Russian counterparts) trigger a permission request, to try
that path.

### D9. Task states and blob states are separate
A blob changes state only on task events from the orchestrator (`BlobStateMachine.reduce`). The reaction to being
addressed (`addressed`) is a separate visual pulse, and on a busy blob it doesn't knock out `working` /
`needsApproval`.

### D10. Orchestrator rules
- A project runs at most one task at a time; the rest wait in the queue (`queued`).
- A repeat of the same `utteranceId` or the same wording within 5 seconds is a duplicate; no new task is created.
- A refinement raises the current task's `revision` and doesn't create a new one.
- A cancel touches only the project's active task (or the first queued one if there's no active one).
- After a restart, `running` / `needsApproval` tasks are marked failed with "Interrupted by an app restart": the
  agent's turn can't be restored, and we won't make up a success. Queued tasks start again.

### D11. Addressing
The order: the exact name or alias (up to 4 words, the longest phrase first) → the color (Russian adjectives in all
forms, English words) → the context of the previous address (90 seconds). The name beats the color. If several
projects fit, the system asks back and never picks one itself. Fillers like "hey / listen / well" are skipped.

### D12. Command intents
"Be quiet / stop" with nothing after them only silence the voice and never cancel a task. A cancel is only
explicit: "stop the task / cancel the task / cancel". "No, … / wait, I meant …" is a refinement.

### D13. The ACP client is copied from savoia and trimmed
`blu/Agents/ACP/` holds adapted files of `Savoia/ACP/`: `JSONRPCConnection` (JSON-RPC over stdio, a reading thread
per descriptor), `JSONRPCError`, `ACPJSON`, `ACPTypes`, `ACPClient`, `ACPAgent` (`ACPAgentDefinition` +
`ACPAgentProcess`) and `LoginShell` from `AgentToolchain`. Everything tied to savoia is gone: settings
(`ConfigurationStore`), MCP servers, picking models and modes, `session/list`, installing adapters through npm,
`AttributedString` hints, logging. `fs/read_text_file` and `fs/write_text_file` are not supported and not declared in
`clientCapabilities`: Codex and Claude edit files with their own tools inside the session's `cwd`, so there's no
point in giving them one more write channel. Protocol enumerations (`kind`, `status`, `stopReason`, the kind of a
permission option) are kept as strings: a new value from a fresh agent version doesn't break decoding the message.
The "connection closed" error code became local (-32099), so it isn't confused with ACP `auth_required` (-32000).

### D14. One agent process per type, a session per project
`ACPAgentAdapter(.codex)` runs `codex-acp`, `ACPAgentAdapter(.claude)` runs `claude-agent-acp`. The process starts
with the first task and restarts if it died. The environment comes from an interactive login shell (`LoginShell`):
a GUI app doesn't have the user's PATH, and node lives under `~/.nvm`. Every project gets its own ACP session with
`cwd` = the project folder, so tasks of different projects run in parallel in one process. Without a folder the task
fails at once with "The project has no folder". The launch command is injected (`ACPAgentDefinition`); tests put a
fake agent in Python in its place.

### D15. Reusing a session
The orchestrator passes the `sessionId` of the project's last task. If the session is already open in the current
process with the same folder, it is used as is. Otherwise, if the agent declared `loadSession`, `session/load` is
called (the history the agent sends while loading doesn't go into the progress). If loading failed or the project
folder changed, `session/new` is created. A new turn in a session waits (up to 15 s) for the previous
`session/prompt` to end, for example after a cancel.

### D16. Permissions and events
`session/request_permission` becomes `approvalRequested` and waits for the user's answer. Nothing is approved
automatically. "Allow" picks `allow_once`, and `allow_always` if there's none. "Deny" picks `reject_once`, then
`reject_always`, otherwise answers `cancelled`; an allow option is never picked on a denial. Several requests in a
turn are shown one at a time. When a turn is cancelled, open requests get `cancelled`.
`session/update` becomes short progress lines: the agent's text comes out by lines and sentences, not by tokens;
tools as "▸ <name> (<status>)", only at start, finish or error; the plan as "Plan: …". The agent's thoughts are not
shown. The task's outcome is the text after the last tool call (the final answer); the whole text of the turn is saved
as the "Agent's answer" artifact. `stopReason`: `end_turn` → done, `cancelled` → cancelled, anything else → an error
with a clear reason. When the process crashes, the tail of stderr goes into the error.

### D17. Artifacts from tool calls
Every file the agent changed with a successful tool call gets an artifact: `.diff` if the call's content had a diff,
otherwise `.file` from the `locations` of `edit` / `delete` / `move` tools. The path is in `metadata["path"]`, the
`uri` is `file://`. The diff text itself isn't saved yet; the Stage 4 viewer will show it.

### D18. Sign-in through the system Terminal
An ACP error with code -32000 (`auth_required`) or a message with the words auth / login / unauthorized becomes
"Sign-in needed: run `codex login` in Terminal" (for Claude, `claude`, then `/login`). `AgentLogin` writes a temporary
`.command` script (`#!/bin/zsh -il`, so nvm and the PATH from `.zshrc` are picked up) and opens it in Terminal.app.
AppleScript isn't used: it needs the Automation permission and a key in Info.plist. The "Sign in in Terminal" button
is in the project editor (along with the adapter's status: `command -v` in a login shell) and in the result panel on
such an error. The app never reads the CLI tokens.

### D19. Agent processes don't outlive the app
Every launched process is registered in `ACPProcessRegistry`; on `NSApplication.willTerminateNotification` they all
get SIGTERM. Agents are launched through `exec`, so the PID is the agent itself, and if the app crashes they exit on
EOF at stdin. `SIGPIPE` is ignored, so writing to a dead process doesn't bring the app down.

## 2026-10-29

### D20. Floating blobs are the main mode
Every blob is its own transparent borderless `NSPanel` above all apps and on all desktops. The window takes the
mouse only over the ball itself or its label; other clicks go through to the apps below. One display link and one
`BlobAnimator` for all windows, the same shader, with a transparent-background flag. The mode is on by default; the
main window then doesn't open at launch (`defaultLaunchBehavior(.suppressed)`) and can be called from the menu bar
menu. Turning it off: the "Floating blobs" switch in the settings, in the menu, or `-floatingBlobs NO`.
- The result opens in a translucent panel next to the blob; in this mode it isn't duplicated in the main window.
- The project editor is an ordinary small window: it needs the keyboard and the folder picker.
- A Spotlight-style command bar on ⌥Space (Carbon `RegisterEventHotKey`, no Accessibility permission). If another
  app already took ⌥Space, ⌃⌥Space is used; the actual shortcut is shown in the menu. The hotkey is registered only
  in floating mode. The command bar window is exactly the size of its content and doesn't catch clicks around it.
- In tests (the host app under XCTest) no floating windows are created.

### D21. The voice is GPT-Live 1 over WebSocket, client delegation
`wss://api.openai.com/v1/live/sessions`, the first message is `session.start` (`gpt-live-1`, the `marin` voice,
PCM16 mono 24 kHz in base64, `delegation.type = "client"`). No WebRTC: a native app has its own audio anyway, and a
WebSocket is simpler and needs no separate server. The protocol was checked live before implementing it.

Client delegation rather than Responses: our agents and our orchestrator do the work, and the voice model gets only
commands and short verified statuses (spec §12).
- `session.delegation.created` carries no text. The user's utterance is the `session.input_transcript.delta`
  fragments with `start_ms` below the delegation's `offset_ms` that no previous delegation took
  (`LiveTranscriptAssembler`). Before assembling we wait 250 ms for the last fragments to arrive.
- The utterance goes into the same `AppModel.handleCommand` as text: the same router, intents and orchestrator. The
  blobs' answers go back as `session.commentary.append` with the delegation id, and the model retells them.
- A voice command's `utteranceId` is `voice:<delegation id>`, so a repeat of the same delegation doesn't create a
  second task (D10).
- The task's outcome, an error and a permission request are voiced under the id of the delegation that started the
  task. If the delegation belonged to a previous connection, we send without an id (the server rejects unknown ids).
  The outcome has no code blocks and is cut to 300 characters (`VoicePrompt.speakable`).
- The session's instructions are put together on every connect: names, colors, aliases and one status line per
  project. Changes to the project list during a conversation go as `session.thinking.append`.

### D22. Interruption, "be quiet" and cancel are separate
- The user started talking over the model (an input transcript came during playback): the local audio queue is
  flushed at once, the state is `interrupted`. The model is full-duplex and yields by itself.
- "Be quiet / stop / hush", with a project name or without, only silence the voice:
  playback is flushed, the tail of the answer is dropped for 1.5 s, and the model gets a "be quiet"
  `session.instructions.append`. It isn't confirmed aloud (`thinking`). Tasks are never touched (D12).
- Cancelling a task is only "stop the task", as in text.

### D23. Audio is AVAudioEngine with voice processing
Apple's echo cancellation (`setVoiceProcessingEnabled`) lets you talk without headphones: the model doesn't hear
itself. Ducking of other audio is minimal. The microphone is converted to 24 kHz mono PCM16 (`CaptureConverter`),
the model's audio plays through `AVAudioPlayerNode`. The local "oop-oop" (`blu/Sounds/upup.wav`, synthesized by a
script) plays through `NSSound`, past the voice channel, right when a blob is addressed. Audio is never saved.

### D24. The microphone only when explicitly turned on; push-to-talk
The voice is turned on with the microphone button (the command bar, the main window's toolbar), from the menu bar
menu or with ⌥⇧Space. The menu bar icon shows that the microphone is listening. The "talk while holding a key" mode:
while ⌥⇧Space isn't held, the model gets silence (the stream must be continuous); pressing it while the voice is off
turns the voice on.

### D25. The OpenAI key is in the Keychain
The key is stored as the generic password `art.shaburov.blu.openai` and entered in the voice settings (⌘,). At launch
only the key's presence is checked (attributes are read without a password prompt); the key itself is read when
the voice turns on and kept in memory until it turns off, so reconnects don't ask the Keychain again. The debug
build is signed ad hoc, so after every rebuild macOS asks for access once ("Always Allow"). With a developer team
this goes away.

### D26. Losing the connection
A dropped socket or `session.closed` while the voice is on means reconnecting with pauses of 1, 2, 4, 8, 15 s and a
new session. After five failures, `error` with the reason "Text commands still work". `invalid_api_key` and similar
errors go to `error` at once. Tasks and agents don't depend on the voice: their state lives in the orchestrator and
SQLite.

### D27. The MacBook's built-in microphone with echo cancellation
Checked on a laptop without headphones. With voice processing on, the input node gives 7 channels at 48 kHz, while
the main mixer runs at 44.1 kHz by default. Because of the rate mismatch the voice unit doesn't start (-10875), so the
mixer is connected to the output explicitly at the microphone's rate. The model gets only the first channel: it
carries the processed voice; the others are raw microphones and reference signals, and mixing them spoils
recognition. The tap and player callbacks are built in `nonisolated` functions: the project is `MainActor` by
default, and an audio thread on such a closure crashes on the isolation check. A failed start takes the graph apart
completely, otherwise a leftover tap crashes the next start. Voice logs: `log stream --level debug --predicate
'subsystem == "art.shaburov.blu"'` (microphone level, what was heard, delegations, answers). A live audio test:
`TEST_RUNNER_BLU_LIVE_AUDIO=1`.

### D28. Project folders: the main one and linked ones
A project has an ordered list of folders (`Project.folders`). The first is the main one: it becomes the `cwd` of
the agent's session. The rest are linked: the agent can read and change them along with the main one. They go into
the official ACP field `additionalDirectories` of `session/new` and `session/load`. Both `codex-acp` and
`claude-agent-acp` declare `sessionCapabilities.additionalDirectories` and add these folders to their write sandbox.
If the agent didn't declare the field, the list of folders is prepended to the prompt. Missing folders and a repeat
of the main one are not sent.
- Storage: the local table `project_folders` (id, projectID, path, sortIndex), not synced (D5). `project_locations`
  is no longer written. Migration v2 moves the old folder from it as the main one (row id = project id).
- A session is reused only if both the `cwd` and the list of linked folders match. With the same `cwd` but another
  list, `session/load` is called with the new list: ACP allows that. Otherwise `session/new` is created.

### D29. A git worktree for every task
The project setting `worktreePerTask` (synced with the other settings). It is on in new projects and off in old
ones. It applies only to real agents: the mock never touches files. Before a task starts, `GitWorktrees`:
- finds the main folder's repository (`rev-parse --show-toplevel`) and creates
  `git worktree add -b blu/<project>-<task words>-<6 characters of the id> <path> HEAD`. The branch name is
  transliterated into Latin. Worktrees live in `~/Library/Application Support/blu/Worktrees/`, not in the
  repository: nothing needs adding to `.gitignore`;
- if the main folder is a subfolder of the repository (a monorepo), the agent works in the same subfolder of the
  worktree;
- if the folder isn't a git repository or has no commits, the task runs right in the folder, and the progress says
  why. Uncommitted changes of the main folder don't get into the worktree; a line says so too.

When the task ends:
- no changes (clean and no new commits): the worktree and the branch are removed;
- the task is done: everything is committed to its branch (`git add -A`, `git commit`) as the user from their git
  config. If there's no name, the commit is from "blu". Hooks aren't disabled: if a hook fails, the changes stay
  uncommitted and the reason shows in the progress. The worktree stays on disk to look at (and for the preview in
  Stage 4);
- an error or a cancel: the worktree stays as it is.

The result panel has a "Working copy" card: the branch, the path, "Show in Finder", "Remove the working copy"
(`worktree remove --force`). A branch with commits stays then; an empty one is deleted. Merging is manual for now:
`git merge blu/…`.

Every task in a worktree is a new `cwd`, so the agent's session doesn't carry over between tasks: the agent doesn't
see the history of earlier tasks. One task per project at a time (D10) still holds. Worktrees make parallel tasks
in one project possible, but then "cancel the task" and refinements must be addressed to a specific task, which is
separate work. git runs as `/usr/bin/git` with the login shell's environment (D14), so hooks find node and the
rest.

### D30. Addressing by the place on the screen
"Top left, make a menu", "the one on the right, …", "the middle one, …", "blue on the right, …", "the right blue
one: …". The order in the router: name/alias → place (with a color or without) → color → context (D11).
- Words: left/right/top/bottom/middle in every form the language has (adjectives, adverbs, "the most…"); a word
  only counts in full, so "rightly" or "centering" isn't a place.
- A place counts as an address only if it can't be taken for part of the command: a marker before it ("the one
  that", "the blob") or punctuation or the end of the phrase after it. "Change the top menu" and "Blue, add a button
  on the right" stay commands.
- Picking: positions are the blobs' centers in points, the y axis down. "Left" is the smallest x, "top" the smallest
  y, "middle" the one closest to the center of all blobs. Axes add up. If the second candidate is less than 50 pt
  behind, the system asks back, as with an ambiguous color. A clarification can be answered with a place too
  ("the right one").
- Positions come from the floating windows (the panels' frames), and without them from the main window's canvas
  (`BlobAnimator.frames`). If positions are unknown, the place isn't recognized and the phrase goes on in the usual
  order.
- The voice model is told that an address by place is an address to a project too and must be delegated word for
  word. The model doesn't know the coordinates themselves.

### D31. A blob is a project: created at once, set up later
"New blob" (a right click on a blob, the menu bar menu, by text or voice: "a new blob", "create a project Shop")
creates the project at once and puts its blob on the screen. First the form, then the blob: not anymore.
- The color is the first free one in the palette (if all are taken, the rarest). The temporary name is the color's
  name ("Orange", or "Orange 2" if taken), so the blob can be addressed right away. The agent is that of the latest
  project with a real agent, otherwise the mock. The worktree is on.
- From the menu the blob appears under the cursor, shifted if there's a blob there already. One created by a command
  appears at the cursor too.
- A small panel opens next to it: the name and the folder, "More…" leads to the full editor. Closing the panel
  doesn't delete the blob.
- A folder can be dropped from Finder onto the blob. If there's no main folder yet, the folder becomes the main one,
  and the temporary name changes to the folder's name. If there is a main one, the folder is added as linked.
- The blob's menu has "Delete…" with a confirmation: creating blobs became easy, removing them should be easy too.
- The main window still creates a project through the form, as before.

### D32. A language model parses the commands, not rules
The rules (D11, phrase parsing in D12 and D30) couldn't cope with live speech: grammatical cases of a
project's name, slips of the tongue, recognition debris ("Pebbles. Hey Can't han Listen…"), answers to the agent's
questions ("the first one"). Now an LLM parses every utterance, typed or spoken. The code checks the
answer and carries it out. There's no fallback on rules: without a key or network the command doesn't run, and the
app says why.
- Layers, so the model is easy to replace:
  - `CommandParser`: an utterance and a `CommandScene` in, a `ParsedCommand` out;
  - `ModelCommandParser`: the prompt, the JSON schema and decoding the answer (`CommandPrompt`), shared by any
    model;
  - `LanguageModel`: one method "instructions + utterance + schema → JSON". Now that's `OpenAIResponsesModel`
    (Responses API, strict JSON schema, `store: false`). Another model is one more implementation of
    `LanguageModel`.
- `CommandScene` holds only what may go outside (spec §12): names, aliases, colors, the place on the screen in words
  ("on the right at the top of the screen; topmost", from the blobs' coordinates with a tolerance of 0.06), the last
  task and its status, the tail of the agent's answer if it asked a question, the last address and how many seconds
  ago, a pending clarification, the last 6 lines of the conversation. The model confused bare coordinates; the
  description in words, it doesn't.
- The model's answer: `intent` (instruct, refine, cancel_task, stop_speaking, show_result, collapse, status,
  attention, new_blob, unclear), `project_ids` (the short ids p1, p2… are mapped back to UUIDs, unknown ones are
  dropped), `command` (a cleaned-up wording for the agent), `new_blob_name`, `question`. Several projects: we ask
  back and never pick one (as before). Cancelling a task is only explicit, "be quiet" doesn't cancel a task: these
  are the prompt's rules, and a live test checks them.
- The model is `gpt-4.1-mini`, the `commandModel` setting in defaults. On real transcripts it is more accurate than
  `gpt-5.4-nano` and faster than `gpt-5.4-mini`. The latency is ~3 s, ~2 s of which is the network to
  api.openai.com from this machine (an empty API request takes as long). The voice model says "one moment"
  meanwhile.
- One OpenAI key for the voice and the parsing: `CachingSecretStore` reads the Keychain once.
- The rules remain only in tests (`bluTests/Support/RuleCommandParser`) as a stand-in parser: the AppModel and
  voice tests check the wiring without the network. A live test of the model: `TEST_RUNNER_BLU_LIVE_PARSER=1`.
- The voice hands over only the last utterance: the transcript fragments back to a pause longer than 2 s; earlier
  ones are dropped. Otherwise everything said since the previous handover got into the command.
- If the agent finished with a question, the voice model gets the whole question, and the parsing model turns the
  answer ("the first one") into a task the agent understands, for the same project.
- Voice and parsing logs are at the `notice` level and are kept: `log show --last 1h --predicate 'subsystem ==
  "art.shaburov.blu"'`.

### D29, refinement: a project's tasks continue one worktree
Before, every task got its own worktree and a new agent session. Because of that, an answer to the agent's question
went to a session that never saw the question. Now the first task creates the worktree, and the project's next
tasks continue in it, in the same agent session. The changes of every task are committed to the shared branch as a
separate commit. A task without changes leaves the worktree in place (the "No changes" state). A new worktree and a
new session appear only after "Remove the working copy". On removal the branch stays if it has commits of its own
(`rev-list <branch> --not --exclude=<branch> --branches`).

### D33. The parsing model decides between a new task and continuing the conversation
The model's answer has a `conversation` field: `continue` or `new`. It compares the utterance with the project's
last task and the agent's question:
- `continue`: an answer to the agent's question, a refinement or more of the same work. The task goes into the same
  ACP session and the same worktree, and the agent sees the whole history.
- `new`: another goal or another part of the project, and also the project's first task. The orchestrator starts a
  new ACP session and, if worktrees are on, creates a new worktree from the current HEAD. The previous worktree
  stays with its branch. The progress shows a line saying the agent starts a new conversation.

The flag lives only in memory until the task starts. Queued tasks restored after a restart continue the previous
conversation. The live test `LiveCommandParsingTests` checks both cases.

### D34. Several conversations with the agent in one project
A task has a `conversationId`. Tasks with one id are one conversation: one ACP session and one worktree, the tasks
take turns. A project can have any number of conversations.
- **Where a command goes** is decided by the parsing model. The `conversation` field has three kinds: `continue`,
  the current (latest) conversation; `new`, a new one; `c1`, `c2`…, back to an older conversation ("about the
  version, the first one"; "cancel the README"). The model sees the
  project's list of conversations: the topic (the first task), the status, whether it is running now, the agent's
  question. The same field addresses a cancel, a refinement and a status. Answers are steadier with
  `temperature: 0`.
- **In parallel** conversations run only if the main folder is in a git repository and worktrees are on: every
  conversation has its own working copy, and they don't get in each other's way. A plain folder runs one task of the
  project at a time (D10), the rest wait in the queue. That is the folder lock. Finer locks (per file, "reading is
  fine, writes take turns") are a "to think about" item of the ROADMAP.
- **A cancel** that doesn't name a conversation stops the task started last. The button in the panel cancels the
  task of its own conversation.
- **The blob** stays "working" while any conversation works. When there's more than one parallel conversation,
  satellites show around the floating blob, one per conversation: a white ring, working; yellow, waiting for
  permission; dim, queued. The voice names the conversation if there are several.
- **The result panel** is split by conversations: running ones on top, each with its last task in full, the branch
  and the conversation's history.
- **Migration v3**: old tasks with a shared agent session become one conversation, the rest separate ones.

### D35. MCP servers: every project has its own

As in Savoia (`MCPServerDefinition`): a server is a command with arguments and environment variables, or a URL
(Streamable HTTP) with headers. The list lives in the project settings (`ProjectSettings.mcpServers`) and goes to the
agent in `mcpServers` on `session/new` and `session/load`. No MCP client or proxy of our own: the agent itself
(Claude, Codex) runs the servers with its login shell's environment, so `npx`/`uvx` are found.

- **Secrets** are in the Keychain, not in the settings: the settings sync through iCloud, the keys don't. The
  generic password `art.shaburov.blu.mcp`, the account `<project id>/<server id>/<NAME>`. The settings hold only the
  names (`secrets`). A value is read once per launch (D25). If a key is missing, the server is still passed, and the
  task's progress gets a line saying which value is missing.
- **Changing the list** of servers reopens the session (`session/load` with the new list); the conversation's
  history stays.
- A remote server is passed only if the agent declared `mcpCapabilities.http`; otherwise a line in the task's
  progress.
- Project editor ▸ "MCP servers" (only for real agents). The identifier sets the tools' prefix (`mcp__kaiten__…`)
  and doesn't change after creation: the keys are found by it.

### D36. "Always allow similar": the project's rules

The agent asks for permission for every tool call, and "Allow" answered only "once". Now the request card has
"Always: …", "Everything from <MCP server>" and "More ▸ Allow everything in this project". The rule is saved in the
project settings (`ProjectSettings.approvals`) and lives longer than the agent's session; the agent is then given
`allow_always` if it offers that.

- **Similar** (`ApprovalSubject.similarKey`): the same MCP tool; a terminal command with the same program (`git`,
  `npm`); file edits, any, but only inside the task's working copy and the project's folders; otherwise the same
  agent tool or the same kind of action.
- A request a rule covers is confirmed by the orchestrator itself, without the blob and the voice; the task's
  progress keeps an "Allowed automatically (…)" line. A new rule at once confirms the project's requests that are
  already waiting.
- On a permission request the voice says what exactly the agent asks for.
- Removing a rule: "Allowed without asking" in the project editor.

### D37. The blob scatters around the result; two blob styles
The blobs got bigger (a 300×330 window, radius 82). If there's something to show, a click on the blob or "show the
result" doesn't open the text panel: the blob scatters into a big window, and in its frame is a WKWebView with the
result.
- What to show (`PreviewTarget.find`): a web preview artifact, the project's "Preview address", a localhost address
  from the agent's last answer, the last HTML file the agent changed, `index.html` in the main folder. Nothing: the
  old text panel.
- The blob style is in the settings and the menu: "Liquid" (one body; in the stage it flows from a circle into a
  rounded frame, the `blobSheet` shader) or "Murmuration", a flock of hundreds of birds (`Flock`). The flock's cloud
  bends in waves; when scattering, every bird flies off with its own delay, and on the frame several dense small
  flocks hold them, flowing along the edge. States: work, livelier; a call, the cloud swells; a permission and an
  error, some of the birds in another color.
- In the stage: reload, open in the browser, the agent's answer (the text panel over the preview), collapse (Esc or
  a click on the frame). The blob gathers back into its window.
- WebKit warms up when the floating blobs start, and the web view is created right away when scattering (hidden):
  otherwise the first WKWebView stalls the animation.
- Every flock has its own character from the project's seed: tempo, turn, proportions, folds. The small flocks on
  the frame (3–6 of them) have their own speed and direction, length, thickness and rare "bursts" off the edge. A
  flock has up to 1100 birds, but not all at once: the number slowly goes in waves (each flock its own), extra birds
  fly off and fade, then come back. During work there are more birds, when scattering, all of them.
- The user sets the blob's size; it doesn't grow by itself: scroll or pinch over the blob, "Bigger", "Smaller",
  "Normal size" in the menu (from 0.6 to 2.6). The window changes around the blob, the size is remembered per blob.
  The flock's bird count follows the blob's area (1100 × scale², at most 4000: the simulation runs on the main
  thread), so a bigger blob is as dense as a small one up to about 1.9×: new birds fade in, extra ones fly off and
  are dropped.
- Simulation: "Scatter (demo)" in the blob's menu opens a page that builds itself before your eyes. The test (mock)
  agent puts the same page into the result as a web preview, so after its task the blob scatters too. Launching
  with `-stageDemo YES` scatters all blobs around the demo page in turn and collapses them after 9 s.
- The saved places of the blobs moved to a new key with a correction, so the blobs stay where they were.
- The preview command (launching a dev server) doesn't run yet: the server's address has to be given, or the agent
  names it.

### D38. Prompts: the standard ones are files in English, your own are in the database, everything else is data

The models get exactly two texts of rules: "Command parsing" (`blu/Prompts/commands.md`) and "Voice"
(`blu/Prompts/voice.md`). They are in English: models follow English instructions best, while the language of the
answer is the user's (`user_language` in the context; the voice speaks the language it is spoken to in; the task
text for the agent is in the language of the phrase). A comparison on the Russian scenarios: 3/3/3 failed steps out
of 11 against 3/4/3 for the previous Russian prompt.

- **Everything else is data, not instructions.** The parsing context (projects, the place on the screen,
  conversations, the last address, recent lines) and the voice context are JSON with English keys. Messages to the
  voice mid-session are `VoiceEvent` events (`task_completed`, `approval_needed`, `missed_while_voice_off`…); how to
  voice them is written in the voice rules. Not a single natural-language instruction to a model is left in code.
- **Your own versions** are the `prompts` table (the id is fixed per prompt kind), synced through iCloud. The
  standard text the edit was made from is kept too. The standard files live in the signed bundle and update with
  the app; at launch a changed standard text is merged into the edit with a three-way merge (`git merge-file`); on a
  conflict the edit stays as it was, marked "needs a look".
- **Settings ▸ Prompts**: the editor, "Edited", a comparison with the default, "Reset to default", "Keep mine" / "Use
  the default". The prompt is read on every use: an edit (a synced one too) applies at once, the voice prompt on the
  next connect.
- **Development and evals**: `BLU_PROMPTS_DIR` (or `defaults write art.shaburov.blu promptsDirectory …`) replaces the
  standard texts with a folder on disk, without a rebuild.
- A broken text breaks nothing: the JSON schema sets the answer's format, an unknown intent is "unclear".

### D39. English by default, Russian as a localization; the voice language is a setting of its own

English is the source language of everything: code, comments, docs, prompts and the UI. The UI strings are in the
String Catalog `blu/Localizable.xcstrings` (English keys, Russian as the first localization; the microphone usage
text is in `blu/InfoPlist.xcstrings`). The forced `ru_RU` locale is gone: the UI language is the system's. Strings in
code are `String(localized:)` or SwiftUI literals; a key with several arguments has positional arguments in Russian
where the words swap places.

- **Two languages, two sources.** The UI follows the system. The voice and the commands follow Settings ▸ Voice ▸
  "Voice and command language": "Same as system" (`Locale.preferredLanguages`) or a specific language
  (`VoiceLanguage`, the `voiceLanguage` default). It sets `user_language` in the parsing and voice contexts; the voice
  still answers in the language it is spoken to, and the task for the agent is written in the language of the
  phrase. The voice picks a change up on its next connect, the parser on the next phrase.
- **No recognition hint.** GPT-Live's `session.start` has no language field for the input transcript (checked in the
  OpenAI docs on 2026-10-29), so the setting only sets `user_language`. Once a provider has such a hint, the same
  setting feeds it.
- **The rules stay in English and are not duplicated per language.** If a language ever needs a prompt of its own,
  the lookup can grow `Prompts/<language>/…`; not now.
- **Data for the models follows the voice language, not the UI's.** Color names in the parsing and voice contexts
  and in voice events (`color_in_user_language`, `color`) come from the catalog in the voice language
  (`BlobColor.name(inLanguage:)`, `Localization`), falling back to English when the app has no such localization.
  The app's replies in `app_reply` and in the parser's `recent` lines are data too: they are localized like the UI,
  and the voice rules tell the model to retell them in the user's language. The pending command in the parsing
  context (`pending_command`) and the agent-facing wording ("Refinement: …" appended to a queued task, "Linked project
  folders: …" for agents without `additionalDirectories`) are English and never localized.
- **Blobs named after their color** stay temporary in any language: `hasTemporaryName` checks the color's name in
  every localization, so a Russian "Green 2" made under a Russian UI still takes the folder's name under an English one.
- **Tests** run with `-testLanguage en` (`scripts/test.sh`) and check the app's words in English. The voice scenarios
  set the voice language of the person who spoke (`VoiceScenario.language`, Russian for the real sessions). A small
  synthetic English scenario (`english-basics`) checks the rules and the context outside Russian; the cassettes were
  re-recorded with the new context, and the Russian scenarios kept the same 3 known issues. It should be replaced
  with real English phrases once there are sessions.

### D40. Models come from the providers' lists; the default is chosen by evals
The command parsing model (`gpt-4.1-mini`) and the voice model (`gpt-live-1`) were hardcoded. `GET /v1/models`
now gives `shutdown_date`, and `gpt-4.1-mini` has one (2027-01-14): it is old.
- `ModelProvider` is the way a backend lists its models: `fetchModels`, `supports(model, capability)`, a short
  list of preferences and a fallback. `OpenAIModelProvider` asks `GET /v1/models` with the user's key; an on-device
  backend (Apple Intelligence, roadmap item 7) will report whether its model is available. Only OpenAI is
  implemented: without a Foundation Models `LanguageModel` there is nothing to pick on the device yet.
- `/v1/models` lists no capabilities. Command parsing needs strict JSON-schema output: text models of the GPT-4o
  generation and later, without audio, image, search, embedding and the other special-purpose models. The voice
  needs a model of the GPT-Live session protocol (`gpt-live-*`, not transcription or translation); `gpt-realtime-*`
  speak the Realtime API, which `GPTLiveVoiceSession` doesn't. Checked live: `gpt-live-1` refuses a JSON schema,
  `gpt-realtime-*` aren't served by the Responses API. A wrong guess shows as the model's own error on first use.
- `ModelCatalog` keeps every provider's list in `models.json` in the data folder and refreshes it in the background
  when it is older than 6 h. It refreshes only when the key is being read anyway (a command, the voice
  connecting, Settings ▸ Models), never at launch, because reading the key may ask for the Keychain password.
  A failed refresh keeps the old list and isn't retried for 10 minutes; with no list at all the fallback is used.
- Settings ▸ Models: a picker for command parsing and one for the voice, "Automatic (…)" first, models with a
  `shutdown_date` marked old. The pick is in `UserDefaults` (`commandModel`, `voiceModel`, the old key kept).
  The parser looks the model up for every command; the voice reads it on every connect.
- Automatic is the first preference that is listed and has no `shutdown_date`; else the newest listed model
  without one; else the fallback. An explicit pick holds while the provider serves it, even an old one (Settings
  warns); a model that's switched off or gone falls back to automatic.
- The preferences come from `scripts/test.sh eval` (D41), 3 runs of every scenario, reasoning effort `low`:

  | model | steps passed | p50 / p90 |
  |---|---|---|
  | gpt-6.1-terra | 98% | 2.0 / 2.5 s |
  | gpt-5.6-luna | 96% | 2.0 / 2.9 s |
  | gpt-6-astra | 93% | 2.1 / 2.5 s |
  | gpt-6-luna | 91% | 2.3 / 3.1 s |
  | gpt-5.4-mini | 82% | 1.8 / 3.3 s |
  | gpt-4.1-mini | 78% | 1.3 / 1.6 s |

  So: `gpt-6.1-terra`, `gpt-5.6-luna`, `gpt-6-astra`; the fallback is `gpt-6.1-terra`. Prices of the gpt-6
  models aren't in `evals/prices.json` yet, so cost wasn't compared. Three runs is a small sample: rerun with more
  when choosing again.
- Request parameters (`OpenAISampling`): models differ in what they take, and names don't tell. The gpt-6 and
  gpt-5.6 models refuse `temperature`; the allowed `reasoning.effort` values differ per model (`none` for some,
  `low` and up for others, only `medium` for `chat-latest`); gpt-4.1 takes no reasoning. The old rule (prefix
  `gpt-5` or `o` → reasoning) was wrong for both the new models and any `o`-named model. Now the first guess is
  `temperature: 0` for gpt-3/gpt-4 names and the wanted effort (`low`) for the rest. A 400 names the parameter
  and lists the allowed values, so the request is corrected from it: the nearest allowed effort at or above the
  wanted one, or temperature, or neither. What worked is remembered per model in `UserDefaults` (`modelSampling`),
  so only the first request ever pays for the correction.
- Tests never name a model: live tests, recordings and evals take `TestModels.command()` / `TestModels.voice()`:
  `BLU_COMMAND_MODEL` / `BLU_VOICE_MODEL` (passed through by `scripts/test.sh`), else the app's pick, else
  automatic over the app's cached list, else the fallback. A cassette's `model` field names the model that recorded
  it. The cassettes were re-recorded on `gpt-6.1-terra`; two `known` steps of `vite-and-board-in-parallel` pass on
  it and lost the mark. The live check of "the one at the top, what's up?" no longer compares the conversation:
  for a status question it doesn't change what is reported.

### D41. Evals over the voice scenarios, in Swift, no outside library

- **Why our own.** There is no usable eval library for Swift, and the checks are about the app's behavior — a new
  conversation, a parallel start, the task text the agent gets — which exist only inside `AppModel` and the
  orchestrator. So the eval reuses the scenarios and their harness: a step returns its checks (`StepOutcome`), the
  test profiles turn failures into issues, the eval counts them. One set of scenarios, two ways to run it.
- **The profile.** `scripts/test.sh eval` runs every scenario N times (5) on each model × prompt version;
  `ScenarioEvalTests` (`BLU_EVAL=1`). Prompt versions are folders laid out like `BLU_PROMPTS_DIR`, but the eval reads
  them itself and hands the rules to `ModelCommandParser.rules`, so several versions compare in one process.
- **What is measured.** The pass rate per step and overall, which checks fail, parse latency (median, p90), tokens
  and price. `LanguageModel.respondWithUsage` returns the provider's `usage` (a default implementation for backends
  that don't report it); prices are data in `evals/prices.json`, not code. Provider errors are counted apart.
- **Known steps are measured too**, with the rate shown with and without them: a known issue that passes 4 of 5
  times is almost fixed, and a known step at 100% is a mark to re-check.
- **Comparisons and the gate.** Against the run's first configuration (the reference), against the committed
  baseline (`evals/scenarios-baseline.json`, the same model and prompt label, or the old reference for a new
  default model) and against the previous run. A drop of the overall pass rate against the reference or the
  baseline fails the profile when it is over `--max-drop` (5 points) and not noise (a one-sided two-proportion
  z-test, p < 0.05): with 75 samples two runs of the same thing differ by about ±5 points. The previous run is only
  reported (it may have been an experiment). The report gives 95% intervals.
- **Predictability.** Network failures, 408, 429 and 5xx are retried by the eval (and counted). Checks test behavior,
  not wording: `instructionHas` takes alternatives (`"a|b"`), and a step whose two possible intents act the same
  checks the behavior only. The harness's `agentAnswers` used to fire before the scripted agent had the task (the
  orchestrator prepares a worktree first), so the answer was lost and later steps ran in another situation than the
  scenario's; it now waits, and a lost answer fails the next step as `setup`. Cassettes match by utterance only, so
  the replay didn't notice; they were re-recorded.
- **Scenario projects and languages.** The scenarios use made-up projects (`Pebble`, a git repository, cyan;
  `Lantern`, a plain folder, blue) and Jira as the tracker (the agent is scripted: no token needed). The Russian
  scenarios keep the real sessions' phrases with the names replaced; each has an English twin (`-en`) with the same
  steps and expectations. An answer to the agent's question is `instruct` in the same conversation: the app sees a
  question from its answer as a whole (D42), so the scripted answers keep the agents' own words, with or without "?".
- **What is committed.** The baseline (`.json` and `.md`) and the prices; per-run reports in `evals/runs/` are
  git-ignored. A prompt or model change commits a re-accepted baseline with it, so the diff shows its effect.
- **Measuring, not fitting.** The eval never changes a prompt; prompts change by general rules only (AGENTS.md).
- **Voice providers (ROADMAP 10)** plug in as another suite over the same report: the provider as the subject,
  `voice.md` variants as prompts, spoken phrases as cases, `first_audio_ms`, `barge_in_ms` and cost as metrics
  (`evals/README.md`).
- **promptfoo** was considered for comparing models in a browser and left out for now: it would see only the parse
  JSON (intent, addressee), not the app-level checks. If wanted, an export of a run's recorded (instructions, input)
  pairs with assertions on the parse fields is an add-on, not a replacement.

### D42. Understanding text is the model's job; the agent's answer goes to the models as data

- **The rule** (AGENTS.md): whether an utterance or an agent's answer is a question, an answer, a refinement, which
  project or color it names, a word in another case — the model decides, from raw text in the JSON context and a
  general rule in `commands.md` / `voice.md`. Code does only mechanical things: trim, compare identical strings, cut
  to a length. No `contains("?")`, ending parsing, keyword lists or regexes over people's or agents' words.
- **What changed.** The app used to tell "the agent asked something" by a "?" in its answer (`agentQuestion`), and
  only then showed the parser `agent_question` and the voice `agent_question` instead of `summary`. Agents ask
  without a question mark ("tell me the name and I'll look"), and then the user's answer read as a refinement. Now
  the parser gets `agent_answer` for every conversation whose last task finished, the voice always gets the
  `summary`, and the rules say how to read them: an answer that offers options or asks to choose, name or confirm
  something is waiting for the user. A long answer is cut to its beginning and end (`VoicePrompt.speakableEnds`),
  mechanically.
- **The audit** (2026-10-30). Also found: Russian color stems in `BlobColor` (only the tests' offline rule parser
  used them: moved to `bluTests/Support`); left as they are, being mechanical or not about people's words —
  `TextNormalizer` (identical-text dedupe of repeated transcripts and name conflicts), markdown stripping in
  `VoicePrompt.speakable`, the dev-server URL pattern in `BlobStage.localServerURL`, error-message markers in
  `ACPMapping.isAuthError` and the "Supported values are:" parse in `OpenAISampling` (provider and tool messages,
  not speech), the mock agent's approval trigger words (a demo agent, not the app's understanding). The tests'
  `RuleCommandParser` stays a stand-in for the model in offline `AppModel` tests.


## 2026-10-30

### D43. No Russian outside the localization; made-up projects everywhere
D39 made English the source language; this finishes it. Russian is left only where it is the subject:
- the catalogs (`Localizable.xcstrings`, `InfoPlist.xcstrings`) and `LocalizationTests`, which check them;
- the voice scenarios from the real Russian sessions (each with an English twin) and their cassettes and eval
  results: they check that Russian speech is understood;
- one transliteration case in the branch-name test (`GitWorktrees.slug`) and the mock agent's Russian approval words,
  because a Russian speaker's tasks reach them as said.

Everything else is English: the tests' phrases, the fake and scripted agents' answers, the doc examples. The tests'
offline rule parser (`RuleCommandParser` and its lexicons) understands only English now. `TextNormalizer` drops all
diacritics instead of folding one Russian letter. The user's real projects don't appear in the repository: tests,
docs, the demo projects and the UI hint use the made-up `Pebble` and `Lantern` (as the scenarios do since D42).

### D44. Development and release builds keep separate data
The blu in /Applications is the one in daily use; the build from Xcode and the tests must never touch its data or
interrupt its tasks. The Debug configuration is "blu dev" with the bundle identifier `art.shaburov.blu.dev`, so macOS
treats it as another app (its own defaults, microphone permission and, once signed with a container, CloudKit's
Development environment). Everything else is derived from the bundle identifier in `AppIdentity`: the data folder
(`Application Support/blu.dev`), the Keychain services (`art.shaburov.blu.dev.openai`, `….mcp`) and the log subsystem.
Release keeps `art.shaburov.blu` and `Application Support/blu`. `scripts/install.sh` builds Release into
/Applications. Tests run inside the Debug app, so they read the dev app's settings and model list.

### D45. Test profiles are Xcode test plans

- **Why.** The profiles lived only in `scripts/test.sh` as environment variables, so Xcode could run them only by
  hand-editing the scheme. Test plans are Xcode's own way to keep "which tests, with what environment, language
  and options".
- **The format.** The new JSON project (`project.xcproj`) has no schemes or test plans: its vocabulary in Xcode
  27.2's `DevToolsCore` has nothing for them. So the shared scheme is the classic
  `blu.xcodeproj/xcshareddata/xcschemes/blu.xcscheme`, and the plans are `TestPlans/*.xctestplan` (outside `bluTests/`,
  a synchronized folder, so they don't become test resources).
- **One plan per profile:** `Fast` (default), `Parser`, `Record`, `Claude`, `Live`, `Evals`. Not one plan with
  configurations: a plan runs all its configurations on ⌘U, and `Record` or an accepting eval must never run by
  accident. Each plan sets its `BLU_*` variables, `en`/`US` and no coverage, and runs every test: test selection in
  a plan (`selectedTests`) runs nothing for Swift Testing, and the offline tests take seconds. `scripts/test.sh`
  maps a profile to its plan (`-testPlan`), narrows with `-only-testing` (`scenarios` is `Fast` narrowed) and passes
  per-run options as `TEST_RUNNER_*`, which merge with the plan's environment.


### D46. Conversation choice by a decision model (experiment, off by default)

- **Why.** The parser names the conversation in one word (`continue` / `new` / `cN`) with no sign of doubt, so a
  close call silently goes to the wrong conversation (and a new job waits in another one's queue).
- **What.** `DecidingCommandParser` wraps the parser: the conversation becomes a choice question to a
  `DecisionModel` (OpenAI Decisions API, `POST /v1/decisions`, `gpt-6-luna`): the options are the project's
  conversations — first and latest task, status, running, the agent's last answer, what it asks permission for, as
  JSON — plus a new one; the input is the utterance, the addressee, the intent and the recent lines (the API takes
  only user messages). The rules are a third prompt, `conversation.md` (D38), editable like the others. Probabilities
  are renormalized over the addressed project; a status question or a cancellation never goes to a new conversation;
  a project without conversations gets a new one without a request. A margin between the two likeliest below
  `conversationAskMargin` makes the app ask ("Is it about “A” or a new conversation?"); the next utterance is first
  checked against that question (the same model, the options plus `other`) and runs the waiting command.
- **Modes** (`conversationChooser`, Settings ▸ Models): `parser` (default, as before), `afterParse` (the decision for
  the parser's project, a second call after the parse), `concurrent` (both calls at once; the decision chooses over
  every project's conversations, the parser's project picks which count). The decision model is a model role of its
  own (`ModelRole.decisions`); OpenAI's list says nothing about it, so the provider lists the documented models.
- **Measured** (`scripts/test.sh eval --choosers parser,afterParse,concurrent --ask-margin 0`, 30.10.2026):
  - gpt-6.1-terra, 10 runs: the conversation is right 200/200 in every mode — the current parser makes no
    conversation mistakes on these scenarios (the known «а пока …» case included). Wall-clock parse p50: 1964 ms
    (parser), 2196 ms (afterParse, +230 ms), 1945 ms (concurrent). The decision costs about $0.0001 per call
    (~700 input tokens at $0.10/M, output free) against ~$0.0006 for a parse.
  - weaker parsers, 5 runs: gpt-5.4-nano 92–95% → 100% right conversations, step pass 85% → 95% (afterParse) / 93%
    (concurrent); gpt-5.4-mini 93–96% → 100%, step pass 92% → 99% / 97%. The decision model was wrong on none of
    ~400 steps it chose for.
  - The ask threshold: the decision's leader was never wrong, so a question only costs. With afterParse the lowest
    margin seen is 0.36: 0.3 asks nowhere. With concurrent margins drop to 0.2 (the choice is among all projects):
    0.3 asks on 5–8% of the steps, all needlessly; 0.1 asks nowhere. The parser's own mistakes were not close calls
    for the decision model (asked 0 of them under 0.5): asking does not catch them, the decision simply gets them right.
- **Either/or, a toggle.** It is one or the other, not a safety net: with the toggle on (Settings ▸ Models, "Choose
  the conversation with a decision model" = `concurrent`, the ask margin 0.1 by default) the decision model's choice
  replaces the parser's; the parser's word is kept only for the log and evals. `afterParse` stays for evals. Every
  decision is logged (`commands`: `conversation[ differs]: parser …, decision c1=0.80 new=0.20[ → ask]`), so real
  sessions show where the two would have parted: `log show --predicate 'subsystem BEGINSWITH "art.shaburov.blu" AND
  category == "commands"' --info | grep "conversation differs"`.
- **Not decided yet.** Whether to switch the default — Artem decides after trying it on real tasks. The scenarios have few conversation choices
  (about ten steps per run) and none that the current parser gets wrong; the gain shows only with weaker parsers.

## 2026-11-02

### D47. The site: an Astro landing and a Starlight guide in `site/`

The landing and the user guide live in the repository, in `site/`, as one Astro project: the landing is plain Astro
pages (`/`, `/ru/`), the guide is Starlight under `/docs/` (`/ru/docs/`). One project, so one build, one deploy and
one look; Starlight gives search, the sidebar and i18n.
- English is the default, Russian a localization with the same file names (D39). Names of UI items in the guide are
  the app's own strings from the String Catalog; in Russian a blob is "пятно", as in the UI.
- Links are written from the site root; a remark plugin adds `base`, so the same files serve a domain root and a
  GitHub Pages project path. `SITE_ORIGIN`/`BASE_PATH` come from CI.
- Astro 7 parses Markdown with Sätteri; remark plugins need `@astrojs/markdown-remark`, installed explicitly.
- The guide follows the app: a change of behavior, a setting or a label updates both languages (AGENTS.md).
- Deploy: GitHub Actions (`.github/workflows/pages.yml`) builds on pull requests and publishes to GitHub Pages on a
  push to `main` (the working branch since 2026-11-03; `dev` was renamed to it) that touches `site/`, or by hand.
  The Pages source must be "GitHub Actions".

## 2026-12-21

### D48. Two voice providers: GPT-Live 1.2 and Gemini Live 1

GPT-Live 1.2 came out on 2026-12-18 and Gemini Live 1 on 2026-12-16.
- **GPT-Live 1.2** speaks the same protocol, so it is only the new first preference (then 1.1, then 1) and the
  fallback. An account that doesn't list it yet gets the next one. Its new features aren't used: video needs WebRTC,
  `speech_eagerness` stays at its default.
- **One session, a wire per provider.** `LiveVoiceSession` (was `GPTLiveVoiceSession`) owns audio, states, reconnects
  and key handling; a `VoiceWire` only encodes and decodes messages, with one value per connection. The provider
  follows from the picked voice model, there is no separate setting. The model is fixed from turning the voice on until
  turning it off, reconnects included: the provider decides the microphone's sample rate (24 kHz or 16 kHz).
- **Gemini over the Live Interactions API** (WebSocket, `v1beta`), not the older `BidiGenerateContent`: text turns have
  delivery modes there. `queue` is "say it", `silent` is "keep it in mind".
- **Delegation is a function call**, `delegate_to_app(words)`: the model passes the user's words itself, so there is no
  matching of transcripts by time. The rule for it is in `voice.md`; the declaration only names things. The first
  answer to a request is the function's result, the task's outcome later is a text turn (a call takes one result).
- **Interruption** comes from `output.interrupted`. The user's transcript can't be the sign, as it is for GPT-Live: it
  may trail behind the model's answer and would cut it off.
- **No Gemini Live Duplex 1**, though it is full-duplex like GPT-Live: it takes no text during a session, so it could
  not tell about a finished task; it is also tuned for English and not meant for always-on apps. `gemini-4-live` and
  older speak only the old protocol.
- **Gemini is optional.** Its key is a Keychain item of its own (`<bundle id>.gemini`), without it the provider isn't
  asked for models (`ModelProvider.isConfigured`). "Automatic" never picks Gemini. The OpenAI key is needed either way:
  commands are parsed by an OpenAI model.
- When the server drains a Gemini connection, the voice starts a new session instead of resuming the old one, as with
  GPT-Live: the instructions carry the projects and their last tasks.
- **A rejected key or session start is reported at once** for both providers instead of after five reconnects. Checked
  with a wrong key: OpenAI answers 401 to the handshake, Gemini opens the socket and sends an `invalid_request` error.
- **Not checked live yet:** neither model has been talked to from blu (the key in `.env` has expired, there was no
  Gemini key). Gemini's messages follow Google's guide and its SDK's types (`@google/genai` 3.12.0); `mode` of a text
  turn is only in the types. To check: `BLU_VOICE_MODEL=gemini-live-1` with the live voice test (README).

### D49. ACP v2 next to v1, opt-in

ACP v2 is in Preview since 2026-11-20 (checked against schema `v2.0.0-beta.8`). It is not stable, and clients are
advised to keep it opt-in and not to drop v1, so blu speaks both.
- **The setting.** Settings ▸ General ▸ "ACP v2 (preview)" (`acpV2` in the defaults, `ACPSettings`), off by default.
  Off, `initialize` asks for version 1 in the v1 shape, exactly as before. On, it asks for version 2 in the v2 shape,
  and **the agent picks**: one that only knows v1 answers with 1 and the same connection goes on in v1. The setting is
  read before a turn; a running agent process is replaced when no other turn needs it.
- **Where the difference ends.** `ACPClient` hides the lifecycle: a prompt returns when its work is over, in both
  versions. `ACPAgentAdapter` and `ACPMapping` translate the two kinds of updates and permission requests into the same
  `AgentEvent`s. The orchestrator learned one thing, and it has no version in it: an agent may withdraw a permission
  request (`approvalWithdrawn`).
- **The end of a prompt** (`ACPv2Session`, no I/O). The answer to `session/prompt` only says that the message was
  inserted. The prompt is over at the first transition from active to `idle` after that; repeated `idle` snapshots and
  the end of other work (cancelled earlier, or the agent's own) don't count. An `idle` without a stop reason is a
  failure: the agent didn't say the task is done.
- **`session/resume` without a replay.** blu keeps its own transcripts, so it never asks for the history. Whatever is
  replayed anyway stays out of the turn, as does a late patch of an earlier turn's message or tool call.
- **Updates are patches by id.** `ACPTurnTranscript` keeps messages by id and applies patches to the stored tool call.
  A permission request may name a call only by id; its title, files and the project's approval rules come from the
  stored call.
- **A request that doesn't say what it is about** (no `subject`, or an unknown one) has no `ApprovalSubject`, so no
  approval rule covers it: the agent's prose is not something to match rules against.
- **Subagents.** Sessions announced by `subagent_update` belong to the root session's turn. Their text and state stay
  out of the answer, the files they change count as the task's, and their permission requests reach the user marked
  with the subagent's title.
- **MCP servers** need an absolute `command` in v2 (adapters refuse `npx`), so blu looks the command up in the `PATH`
  of the server or of the agent; one that isn't found is reported and skipped.
- **Checked with the real adapters** (handshake and `session/new` only, no prompts): claude-agent-acp 0.118.1 and
  codex-acp 2.16.1 answer with version 2; claude-agent-acp 0.79.0 and codex-acp 2.2.2 answer with version 1.

### D50. The direct line: talking to one blob without the dispatcher (experiment, off by default)

How it works step by step: [DIRECT_LINE.md](DIRECT_LINE.md).

- **Why.** Every spoken phrase went through the command parser: about 1.8 s (p50 of the evals), and the agent got a
  rewritten task instead of the user's words. "Addressed last" counted 90 seconds from the user's words, not from the
  agent's answer, so after a few minutes of work the reply had no addressee. Coming back, the answer was retold by a
  dispatcher.
- **What.** With the toggle on (Settings ▸ Voice, `directLine`), a project addressed by voice becomes the partner:
  `AppModel.directLine`, a project and its agent conversation. What is said next goes to that conversation word for
  word. The project's events carry `direct: true`, and the voice speaks for the project in the first person.
- **Whom a phrase is for** is a model's decision, never keywords: one closed question to the decision model (D46's
  role, rules in `direct.md`): `partner`, `app` (anything the app must act on: another project, "be quiet",
  a cancellation, status of running work) or `end` (a goodbye). `app` goes through the parser as before, and if it
  addresses another project the line moves there. The voice model can't decide this itself: GPT-Live's delegation
  carries no label.
- **If the decision fails** (no access to the Decisions API, a timeout, a refusal), the phrase goes to the parser.
- **Silence.** Two minutes after the last words of either side the line closes. The voice's words and the end of the
  agent's work restart the count (its words, not its sound: GPT-Live streams silence too); while the project has work, the line stays open.
- **Voice only.** A typed command neither opens the line nor uses it.
- **Not solved here.** Permission requests are answered with buttons.
- **Checked on the real decision model** (gpt-6-luna, 2026-12-21, the phrases of `LiveDirectLineTests` sent straight to
  the API, three times each): the first version of the rules kept calls to another project on the line ("red, and
  what's new with you?"). Now the rules look at who is called first, and the data has the blobs' places: 66 of 66.
  Calls by place are close (about 0.5 against 0.5), calls by name or color mostly are not. A decision takes about
  1.2 s (p50), far from the 0.23 s that D46's evals suggested, so against the parser's 1.8 s the line saves only
  about 0.6 s; what it really gives is the user's own words and one conversation.
- **Checked end to end** (`LiveVoiceTests.talkToOneBlobDirectly`, two runs on 2026-12-21: gpt-live-1.2, claude-agent-acp,
  synthesized Russian speech): the voice tells the pieces as one speech, close to the text and without repeats, in the
  first person. It still says a short "one moment" before an answer. A question without tools took 3.2 and 4.3 s from
  the user's last word to the voice's first one; the slower one: 1.3 s until GPT-Live delegates, 0.25 s for trailing words, 0.45 s
  for the decision, 1.1 s for Claude, 1 s for the voice. With a file to read it was 8 to 9 s, 6 to 7 of them Claude's.
  Short answers come from Claude nearly whole, so telling along the way helps only with longer work.
- **Not checked live yet:** Gemini Live on a direct line.
- **Speed.** Measured with claude-agent-acp 0.118.1 (single runs, short questions, an empty folder): launching the
  agent and opening the first session took 9.2 s cold and 2.3 s once the files were cached, the next sessions in the
  same process 0.2 s; the first words came 1.1 to 3.3 s after the prompt. So:
  - *The agent gets ready when its blob is called* (`AgentAdapter.prepare`): the process starts and the conversation's
    session is restored; for a new conversation a spare session is opened, and the first turn with the same folders
    and MCP servers takes it. A new worktree isn't made beforehand: a mere hello would leave one behind.
  - *The answer is told while it is being written.* The adapter passes the agent's raw words (`AgentEvent.words`),
    `SpokenAnswer` cuts them into whole sentences without markup, and the voice gets them as `project_says`. When the
    work ends, `task_completed` carries only what hasn't been said. At most 900 characters are told along the way;
    a longer answer is finished by the ends of the rest. "Be quiet" stops the telling.
  - *The log shows where the wait goes*: `speech starts: … after the user's words, … after the app's` (`voice`).
- **More speed** (2026-12-21, after Artem's own try: "there is still a lag"). What was cut is waiting in line, not
  guessing ahead: deciding whom a phrase is for before it is over was considered and turned down.
  - *A mere call doesn't wait for the parser.* The parser and one closed question ("does the phrase only call a
    project?", rules in `calls.md`) are asked at the same time, and a sure "yes" (0.6 or more) opens the line at once.
    Rules of their own, because one text for both questions did badly: 40 of 52 phrases against 48, with false calls
    among the misses. The remaining misses only take the slower way.
  - *An unclear request to a clear project opens the line too.* "Red, come on, answer" left the user with the dispatcher's
    question and no line; now the blob itself asks, and the next words go to it.
  - *Words said while the agent works reach it right away* (ACP v2). There a prompt may be sent in any state; the agent
    takes it into its work or holds it, and the turn ends with the work on both (`ACPClient.join`, `ACPv2Session`).
    Checked with claude-agent-acp 0.118.1 and codex-acp 2.16.1: both take the words in after the current tool call. In v1
    Codex answers the first prompt as if nothing had been said, so v1 is left with the queue.
  - *Refinements an agent can't take are no longer lost.* They used to be dropped when the turn ended; now they become
    the conversation's next task.
  - *The voice knows what the projects are busy with.* `project_state` tells it each project's task, status and current
    step (at most once in 10 s while the agent works), with or without a direct line. So instead of "one moment" it can say
    "Red is adding the dark theme, it's in colors.css now, let me ask". The answer itself still comes from the app or the agent.
  - *Less thinking, as a setting* (`directLineQuick`, off by default). The session's `thought_level` goes to `low` for a
    turn on the direct line and back right after it. On questions about blu's own code (two runs each) it took 11.2 and
    11.8 s instead of 11.3 and 14.8 s, a follow-up 12.8 and 13.1 s instead of 15.6 and 16.2 s; on trivial questions
    there was no difference. The same words may be a coding task, hence a setting and not a default.
  - *Live, two runs* (gpt-live-1.2, Claude over ACP v2, quick answers on): "Lantern, hi" is answered 1.2 and 1.3 s after
    the last word (4 to 5 s before), a question without tools in 2.8 and 2.9 s, one with a file to read in 7.6 and 8.5 s.
- **AHP (Agent Host Protocol) doesn't help here.** It is a layer above ACP for a host that shares sessions between
  several clients; the host itself talks to the agents over ACP, so it adds a hop and takes none away.
- **Names.** The live checks (`LiveDirectLineTests`) call projects by name, alias and color, Russian spellings and
  mishearings included. Calls by place are still the weak spot ("the one on the right, can you hear me?").
