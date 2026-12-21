# blu

A native macOS app: projects are living colored blobs, and you address any of them by name or color: "Blue, fix
the menu", "Lantern, show the result". Spec: version 0.1 of 28.10.2026.

**Stages 0–3** are done: the skeleton, storage, living blobs above the screen, text and voice addressing (GPT-Live or Gemini Live)
by name, color and place on the screen, linked folders and a git worktree per task, a mock agent and the real
coding agents Codex and Claude over ACP. A built-in terminal and artifact viewers are the next stages.

## Build

Requirements: macOS 27 on Apple Silicon, Xcode 27.

```sh
open blu.xcodeproj        # first time: ⌘B → "Trust & Enable" for the pointfree package macros
xcodebuild build -scheme blu -destination 'platform=macOS'
scripts/test.sh           # unit tests and voice scenarios, offline
TEST_RUNNER_BLU_LIVE_AGENTS=1 xcodebuild test -scheme blu -destination 'platform=macOS'   # + live Codex tests
```

Live tests are off by default: they need installed adapters, a login and the network. `TEST_RUNNER_BLU_LIVE_CLAUDE=1`
adds the same test for Claude. `TEST_RUNNER_BLU_LIVE_VOICE=1` runs the voice against the real voice model: the
phrases "Blue, make a menu" and "Red, make a footer", synthesized with `say`, must become tasks of two projects.
The key comes from `OPENAI_API_KEY` or `.env`. `TEST_RUNNER_BLU_VOICE_MODEL=gemini-live-1` runs it on Gemini and also
needs `GEMINI_API_KEY` from the same places.

### Test profiles

`scripts/test.sh <profile>`; live profiles spend OpenAI or Claude quota and are never part of the default run:

| profile | runs |
|---|---|
| `fast` (default) | all unit tests and the voice scenarios replayed from cassettes — offline, ~30 s with the build |
| `scenarios` | only the voice scenarios, replayed |
| `parser` | scenarios and parser checks against the real OpenAI model |
| `record` | like `parser`, and the model's answers rewrite the cassettes `bluTests/Scenarios/Cassettes/*.json` |
| `claude` | scenarios marked `realAgent` with the real Claude over ACP in a throwaway git repository |
| `live` | everything live at once: parser, voice, agents |
| `eval` | the voice scenarios many times on models × prompt versions, with a report in `evals/runs/` ([evals/README.md](evals/README.md)) |

Each profile is also a test plan in `TestPlans/`: in Xcode pick it in Product ▸ Test Plan and press ⌘U. Tests run
with an English UI (set in the plans) and check the app's own words in English, whatever the system language.

Voice scenarios (`bluTests/Scenarios`) are phrases from real GPT-Live sessions, lightly cleaned up. Each goes into
`AppModel` exactly as the voice hands it over, through the real parsing prompt, into the orchestrator and to an agent
the test drives itself: the task stays "running" until the scenario answers for the agent. Each step checks the
addressee, the intent, the task text for the agent, new or the same conversation, and a parallel start or the queue.
The model's answers are stored in cassettes, so the default run is fast and always the same. After changing a prompt:
`scripts/test.sh record`. A step marked `known` is a known issue from a live session: while it is not fixed, the test
stays green; once it is fixed, the replay reports that the mark should go. The sessions so far are Russian; a small
synthetic English scenario checks the rules and the context outside Russian.

**Rule: code and prompts are never fitted to tests.** The app and its agents are general-purpose (for now skewed
towards software development and git). A change must be a general rule that holds for any project and phrase. No
words, names or examples from scenarios in prompts; an example in a prompt comes from another domain and only
illustrates the rule. If a general rule doesn't pass a scenario, the step stays `known`, and the prompt doesn't grow
special cases.

The SQLiteData macros (StructuredQueries, Perception, Dependencies) need a one-time approval in Xcode. After that
`xcodebuild` works without extra flags.

The project uses the new JSON format `blu.xcodeproj/project.xcproj`. The `blu/` and `bluTests/` folders are
synchronized: a new file joins its target without editing the project. More about the format in
[docs/DECISIONS.md](docs/DECISIONS.md) (D1).

## Language

English is the source language of the app; Russian is the first localization (`blu/Localizable.xcstrings`). The UI
follows the system language. The voice and the commands have a language of their own: ⌘, → "Voice" → "Voice and
command language", "Same as system" or a specific one. It goes to the models as `user_language`; the voice answers in
the language you speak, and a task for an agent is written in the language of the phrase (D38, D39).

## How to use

- On first launch five demo projects are created: Lantern (blue), Portfolio (red), Bot (green), Blog (yellow),
  Landing (purple).
- Commands go into the field at the bottom, in any language:
  - `Blue, make a menu` — starts a task for the blue project (mock agent);
  - `Bot, what's up?` — status;
  - `Blue, no, change the sidebar instead` — refines the current task (revision +1, no new task);
  - `Blue, stop the task` — cancels. `Blue, be quiet` does **not** cancel the task;
  - `Lantern, show the result` — expands the blob into the result panel;
  - `Landing, delete the old files` — the mock agent asks for permission, to try that path.
  - `Top left, make a menu`, `The one on the right, what's up?`, `Blue on the right, show the result` — by the
    blob's place on the screen;
- If a name, color or place fits several projects, the app asks back and never picks one itself. You can answer with
  a place too: "the right one".
- Commands are parsed by an OpenAI language model (the same key as the voice; the model is picked in
  Settings ▸ Models, D40), so any wording and grammatical case works. Without a
  key or network, commands don't run (D32).
- A click on a blob expands it; the context menu edits, cancels or deletes.

### Floating blobs (default)

The blobs live right on the screen, above all apps: each is its own transparent window. The style, "Liquid" or
"Murmuration" (a flock of birds), is in the settings. If the agent has something to show (a preview address,
localhost from its answer, an HTML file), a click scatters the blob around a web view with the result (D37);
otherwise a click on the ball opens
the result next to it. The ball can be dragged; a right click opens the menu (edit, cancel the task, delete, new blob).
"New blob" appears right under the cursor with a temporary name after its color. Next to it is a panel with the name
and the folder, and a folder can simply be dropped from Finder onto the blob: the first becomes the main one (and
gives the name), the next ones become linked. The same works by text or voice: "a new blob", "create a project Shop".
Commands are typed in the bar on **⌥Space** (if the shortcut is taken, ⌃⌥Space; shown in the menu bar menu). The
main window with the shared space opens from the menu bar menu; floating mode is turned off there or in the
settings (D20).

### Voice (GPT-Live or Gemini Live)

1. ⌘, → "Voice": paste the OpenAI key, it is saved in the Keychain. On first use macOS asks for access to the
   microphone and to the key (in a debug build, after every rebuild, D25).
2. Turn the voice on: ⌥⇧Space, the microphone button in the command bar or the menu bar menu. Launching with
   `-voiceAutoStart YES` turns it on at once.
3. Talk as you would type: "Blue, make a menu", "Bot, what's up?", "Blue, no, change the sidebar instead". The blob
   answers with an "oop-oop", the model answers by voice, and when the task ends it tells the outcome itself.
4. You can interrupt: the model stops talking, the agents keep working. "Be quiet" silences the voice, "stop the
   task" cancels the task.
5. "Talk while holding a key" mode in the settings: then ⌥⇧Space works like a walkie-talkie.
6. For Gemini Live add a Gemini key on the same tab and pick `gemini-live-1` in ⌘, → "Models" → "Voice" (D48).

Without a key or network the voice shows the reason, and text commands work as before.

### Real agents (Codex, Claude)

1. Install the adapters: `npm i -g @agentclientprotocol/codex-acp @agentclientprotocol/claude-agent-acp`
   and the CLIs themselves (`codex`, `claude`). The app looks for them in the PATH of an interactive login shell,
   so nvm and Homebrew work.
2. Sign in once in Terminal: `codex login` and/or `claude` (then `/login`). The project editor has a "Sign in in
   Terminal" button and the adapter's status ("found" / "not found"). The app never reads the tokens.
3. In the project editor pick the agent and **a folder, which is required**: the agent works in it. Without a folder
   the task fails at once. The agent can also read and change "Linked folders": for example, the backend next to
   the frontend. "Make it the main one" changes where the agent works.
4. "A git worktree for every task" (on in new projects): the task runs in a separate copy of the repository on a
   `blu/…` branch, and your working copy stays as it is. Finished changes are committed to that branch; merge them
   with `git merge blu/…`. If there are no changes, the copy is removed by itself. The result panel shows the
   branch, "Show in Finder" and "Remove the working copy".
5. From there on it is like the mock agent: "Blue, fix the README". The progress, permission requests ("Allow" /
   "Deny") and the outcome are in the result panel. Changed files become artifacts.

A project keeps several conversations with its agent (one ACP session each, D33, D34). The parser decides whether a
phrase continues a conversation, returns to an older one or starts a new one ("separately: …"). With worktrees on, a
conversation has its own worktree and conversations run in parallel; in a plain folder the project runs one task at
a time. Experimental: a decision model can choose the conversation instead and ask when two are equally likely
(Settings ▸ Models, D46). Refinements mid-turn are not passed over ACP: they wait in the queue (D7). If the agent answers that a sign-in is needed, the
result panel shows a "Sign in in Terminal" button.

## Architecture

```
Text / voice (GPT-Live, Gemini Live) → AppModel → CommandParser (OpenAI, the rules in blu/Prompts) → TaskOrchestrator → AgentAdapter (mock | ACP)
                              │                                                                      │
                              └──────────────────────────── task events ←───────────────────────────┘
                              │
                     BlobStateMachine → blobs (Metal shader)
```

| Folder | What's inside |
|---|---|
| `blu/Models` | `Project`, `AgentTask`, `Artifact`, `BlobColor`, states and `BlobStateMachine` |
| `blu/Commands` | command parsing by a language model (`ModelCommandParser`, `CommandPrompt`, OpenAI Responses), the conversation choice by a decision model (D46), the model catalog (D40) |
| `blu/Prompts` | the rules the models get: `commands.md`, `voice.md`, `conversation.md`; your edits in the database (D38) |
| `blu/App` | `AppModel` (projects, blob states, commands, the voice delegate), app entry, `AppIdentity` |
| `blu/Orchestration` | `TaskOrchestrator`: a queue per project, steering or a queue of refinements, cancel, permissions, restore |
| `blu/Agents` | the `AgentAdapter` protocol, `AgentRegistry`, `MockAgentAdapter`, `ACPAgentAdapter` (Codex/Claude), `AgentLogin` |
| `blu/Agents/ACP` | the ACP client from savoia: JSON-RPC over stdio, protocol types, launching the agent process; v1 and, behind a setting, v2 (D49) |
| `blu/Persistence` | SQLiteData (GRDB): a schema by the CloudKit rules, `DatabaseStore`, `CloudSync` |
| `blu/Voice` | `LiveVoiceSession` (WebSocket, delegations, interruption, reconnecting), the GPT-Live and Gemini Live protocols, audio with echo cancellation, the keys in the Keychain, the prompt, "oop-oop" |
| `blu/Floating` | floating blob windows, the result panel next to a blob, the command bar, the hotkey |
| `blu/UI`, `blu/Shaders` | the blob space, one shader for the whole canvas, the result panel, the project editor |
| `bluTests` | unit tests (parsing, states, storage, the orchestrator), the ACP adapter against a fake agent in Python, voice scenarios with cassettes, evals, live tests (off by default) |

Data lives in `~/Library/Application Support/blu/blobs.sqlite`; the Debug build is a separate app, "blu dev", with
`blu.dev/` and its own Keychain items, and `scripts/install.sh` puts the Release build into /Applications (D44). Audio is never saved. CloudKit sync (the `projects` table) turns on only if the app is
signed with an iCloud container (D5, D6).

All architecture decisions are in [docs/DECISIONS.md](docs/DECISIONS.md).

## Next stages

| Stage | What | Notes |
|---|---|---|
| ✓ 2 | Real agents | Done: ACP (`codex-acp`, `claude-agent-acp`), sign-in through Terminal (D13–D19). Next: a `codex app-server` adapter with steering (D7) |
| ✓ 3 | Voice | Done: GPT-Live 1, client delegation, interruption, push-to-talk, "oop-oop", the key in the Keychain (D21–D26). Next: sound intensity into the blob shader |
| 4 | Artifacts | WKWebView with a configurable dev server command, an image viewer, diffs |
| 5 | Terminal | an experiment with libghostty; until then, the system Terminal |
| — | Sync | a developer team + the iCloud capability → `SyncEngine` for `projects` |
