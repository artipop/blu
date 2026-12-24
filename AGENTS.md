# AGENTS.md — blu

Guide for coding agents working in this repository. The app is called **blu** everywhere — in the UI, code, docs and paths. Keep it current when a rule or a structure changes.

## What this is

A native macOS app (Swift 6, SwiftUI, macOS 27, Xcode 27). Every project is a living colored blob floating on the
screen; the user talks to blobs by voice or text — by name, alias, color or place on the screen ("blue, fix the
menu", "the top one, what's up?"). Coding agents (Claude, Codex) do the work in the projects over ACP; the app
parses commands with an LLM, routes them, runs the agents and reports back by voice (GPT-Live or Gemini Live).

The app and its agents are **general-purpose** (for now skewed towards software development and git). Nothing in
code or prompts may assume a particular project, phrase, service or stack.

## Language

- **English is the default language of everything**: code, identifiers, comments, docs, commit messages from now
  on, prompts, and the app's default UI language. Russian (and any other language) is a localization.
- UI strings live in the String Catalog `blu/Localizable.xcstrings` (English keys, Russian translations; D39). Write
  new UI text as `String(localized:)` or a SwiftUI literal in English and add its Russian translation to the
  catalog; Xcode adds new keys on build. Text the models read (prompts, context, agent-facing wording) is English
  and never localized.
- The voice and command language is a setting of its own (`VoiceLanguage`), separate from the UI language.
- **Talk to the user (Artem) in Russian** on this machine, whatever language the repository is in.

## Build and test

```sh
open blu.xcodeproj                       # first time: ⌘B → "Trust & Enable" for the pointfree package macros
xcodebuild build -scheme blu -destination 'platform=macOS'   # Debug = "blu dev"
scripts/test.sh [profile]                # test profiles, see below; they run in the dev app
scripts/install.sh                       # Release "blu" into /Applications (refuses while its tasks run)
```

**Two apps, separate data (D44).** Debug is "blu dev" (`art.shaburov.blu.dev`): its own data folder
(`Application Support/blu.dev`), Keychain items (`art.shaburov.blu.dev.openai`, `….gemini`, `….mcp`), defaults and log subsystem.
Release is "blu" (`art.shaburov.blu`, `Application Support/blu`) — the one Artem uses every day from /Applications.
Develop, run and test only the dev app; never touch the release app's data. Names come from `AppIdentity`, never
hardcode a bundle identifier, folder or Keychain service. When another session holds the default DerivedData, build
with `-derivedDataPath build` (`build/` is ignored).

The project uses the new JSON project format (`blu.xcodeproj/project.xcproj`); `blu/` and `bluTests/` are
synchronized folders — a new file joins its target without editing the project.

Test profiles (`scripts/test.sh`). Live profiles spend OpenAI or Claude quota and are **never** part of the default run:

| profile | runs |
|---|---|
| `fast` (default) | all unit tests + voice scenarios replayed from cassettes — offline, ~30 s with the build |
| `scenarios` | only the voice scenarios, replayed |
| `parser` | scenarios and parser checks against the real OpenAI model |
| `record` | like `parser`, and the model's answers rewrite `bluTests/Scenarios/Cassettes/*.json` |
| `claude` | `realAgent` scenarios with the real Claude over ACP in a throwaway git repository |
| `live` | everything live: parser, voice, agents |
| `eval` | the voice scenarios N times on models × prompt versions, a report in `evals/runs/` (`evals/README.md`) |

Each profile is a test plan in `TestPlans/` (`Fast`, `Parser`, `Record`, `Claude`, `Live`, `Evals`; the shared
scheme `blu.xcodeproj/xcshareddata/xcschemes/blu.xcscheme` lists them, `Fast` is the default), so Xcode runs the
same profiles: Product ▸ Test Plan, then ⌘U. A plan holds the environment (`BLU_LIVE_*`, `BLU_EVAL`), the English
UI and no coverage, and runs every test — the live ones are off without their variables; `scripts/test.sh` adds
`-only-testing` for speed and per-run options (`--runs`, `--models`…) as `TEST_RUNNER_*`. The new JSON project
format has no schemes or test plans (checked in Xcode 27.2), so they stay classic files (D45). Test selection inside
a plan doesn't work for Swift Testing (nothing runs), hence no `selectedTests` in the plans.

The OpenAI key for live profiles comes from `OPENAI_API_KEY` or `.env` (`API_KEY=` / `OPENAI_API_KEY=`; `.env` is
git-ignored). Older live tests use `TEST_RUNNER_BLU_LIVE_AGENTS/CLAUDE/VOICE/PARSER=1` directly.

### Voice scenarios (`bluTests/Scenarios`)

Phrases from real GPT-Live sessions (lightly cleaned; made-up projects `Pebble` and `Lantern`, Jira as the tracker,
each Russian scenario with an English twin `-en`) go into `AppModel` exactly as the voice hands them over, through
the real parsing prompt, into the orchestrator and a `ScriptedAgent` the test drives itself. Each step checks the
addressee, intent, the task text the agent gets, new vs. same conversation, and parallel start vs. queue. The model's
answers are stored in cassettes, so the default run is fast and deterministic. After changing a prompt or the
parsing context: `scripts/test.sh record`, then `scripts/test.sh scenarios`.

A step marked `known` is a known issue: the run stays green and reports it; when it gets fixed, the replay fails with
"Known issue was not recorded" — drop the mark. Real phrases for new scenarios come from the app log
(`log show --predicate 'subsystem == "art.shaburov.blu"' --info` — the release app, where real sessions happen, lines `delegated words:` / `parsed «…» → …`; skip
processes of test runs).

### Evals (`evals/`, `bluTests/Evals`)

`scripts/test.sh eval [--runs 5] [--models a,b] [--prompts builtin,<folder>] [--accept]` runs the same scenarios
through the real model many times and counts every check, `known` steps included: pass rates, failing checks,
latency, tokens, price, and the change against the run's reference, the committed baseline and the previous run. A
drop over `--max-drop` that is not noise fails the profile. Changing a prompt or the model: run the eval, and commit the re-accepted
baseline (`--accept`) with the change. Details in `evals/README.md` (D41).

## Rules

- **Never fit code or prompts to tests.** Every change must be a general rule valid for any project and phrase. No
  words, names or examples from scenarios in prompts; an example in a prompt comes from another domain and only
  illustrates the rule. If a general rule doesn't pass a scenario, the step stays `known` — the prompt doesn't grow
  special cases.
- **Understanding text is the model's job, never character tricks.** Anything that needs to understand what a
  person or an agent said — is it a question, an answer, a refinement, which project, a word in another case or
  language — is decided by a model: the raw text goes to the parser or the voice as JSON data, a general rule goes
  into `commands.md` / `voice.md` / `conversation.md`. No `contains("?")`, no ending or declension parsing, no keyword or stop-word lists,
  no regexes over utterances or agent answers. Code does only mechanical things: trim, compare identical strings,
  cut to a length. Found an existing heuristic: replace it this way and check with the scenarios and the eval.
- **Model choice by evals, not by habit (D40).** Models come from the providers' lists (`ModelCatalog`), the user
  picks them in Settings ▸ Models; "automatic" is the first fresh model of `OpenAIModelProvider.preferredCommandModels`,
  a short list chosen by evals. A model the provider has given a `shutdown_date` is old: never a default, never
  hardcoded. No model name in tests: live tests, cassettes and evals take `TestModels.command()` /
  `TestModels.voice()` (`BLU_COMMAND_MODEL` / `BLU_VOICE_MODEL`, else the app's pick, else automatic over the
  app's cached list); a cassette's `model` field says which model recorded it.
- **Several agent sessions may edit this working tree at once.** Commit only your own changes: check `git status`,
  stage your files or hunks (`git apply --cached` with a filtered diff), never commit or revert other edits.
  Commit only when the user asks; the working branch is `main`.
- **Restarting an app interrupts its running tasks** (they become "interrupted by restart"). Restart the dev app
  freely. Never quit or replace the release app (`scripts/install.sh` included) without asking; it checks
  `~/Library/Application\ Support/blu/blobs.sqlite` for tasks in `running`, `needsApproval`, `queued`.
- **No users yet but Artem: no compatibility with old data.** A rename, a moved folder or a changed format needs no
  migration code, legacy paths or fallbacks — move or drop the local data by hand (quit the app first) and keep the code
  clean. Database migrations stay forward-only as they are; things to clean up before other users come (squashing
  migrations and the like) go to `docs/RELEASE_CHECKLIST.md`.
- When a user-facing behavior, a setting or a UI label changes, update the guide in `site/src/content/docs` (both
  languages).
- Record decisions in `docs/DECISIONS.md` (next free `D` number — check, numbers are shared between sessions) and
  plans in `docs/ROADMAP.md`.

## Architecture

| path | what |
|---|---|
| `blu/App` | `AppModel` (projects, blob states, command handling, voice delegate), app entry and settings |
| `blu/Commands` | `DirectLine` (whom the words said on a direct line are for, D50); LLM command parsing: `CommandPrompt` (rules + JSON situation + JSON schema), `ModelCommandParser`, `OpenAIResponsesModel` (request parameters learned from the API's errors, `OpenAISampling`); `DecisionModel` / `OpenAIDecisionsModel` and `DecidingCommandParser` (conversation choice by probabilities, D46); `ModelCatalog` + `ModelProvider` (model lists, cached in `models.json`) |
| `blu/Prompts` | built-in prompt rules `commands.md`, `voice.md`, `conversation.md`, `direct.md`, `calls.md` (English); `PromptLibrary` — the user's versions in the DB, three-way merge on updates |
| `blu/Orchestration` | `TaskOrchestrator` (one for the app): per project — conversations (each an agent session, optionally a git worktree) and queues; `GitWorktrees` |
| `blu/Agents` | `AgentAdapter`, `ACPAgentAdapter` (Claude/Codex over ACP), `MockAgentAdapter`, approvals mapping |
| `blu/Agents/ACP` | ACP client (adapted from [Savoia](https://github.com/artipop/savoia)): JSON-RPC over stdio, protocol types, process launch; v1 and, behind a setting, v2 (`ACPv2Types`, `ACPv2Session`, D49) |
| `blu/Models` | `Project` (+ settings: worktrees, MCP servers, approval rules), `AgentTask`, `BlobColor`, states |
| `blu/Persistence` | SQLiteData (GRDB), schema by CloudKit rules, `DatabaseStore`, `CloudSync` |
| `blu/Voice` | `LiveVoiceSession` (WebSocket, delegation, interruption, reconnect), a `VoiceWire` per provider (`GPTLiveWire`, `GeminiLiveWire`; D48), audio, `VoicePrompt`, `VoiceEvent`, Keychain |
| `blu/Floating`, `blu/UI`, `blu/Shaders` | floating blob windows, result panel, project editor, settings, Metal blob shader |
| `bluTests` | unit tests, a fake ACP agent in python, voice scenarios, live tests (off by default) |
| `site` | the landing (Astro) and the user guide (Starlight), English + Russian; `site/README.md` (D47) |

Key facts:
- **One orchestrator, one agent process per agent kind**, one ACP session per conversation. Conversations of a
  project run in parallel only when its main folder is a git repository with "worktree per task" on; otherwise one
  task per project at a time.
- **The parser picks the project and the conversation** (`continue` / `new` / an older `cN`) and rewrites the
  utterance into a clean task for the agent. Experimental (D46, off by default): a decision model (OpenAI
  Decisions) picks the conversation instead, with probabilities, and a close call becomes a question to the user
  (`DecidingCommandParser`, Settings ▸ Models).
- **Direct line (D50, experimental, off by default):** a blob called by voice stays the addressee. Until a goodbye,
  another addressee or two minutes of silence, spoken words skip the parser and go to its agent verbatim; a decision
  model first tells whether they are for the agent. Calling the blob warms its agent up (`AgentAdapter.prepare`), and the answer is told while
  it is being written (`SpokenAnswer`). A mere call is recognized next to the parser, not after it (`calls.md`). Words said while
  the agent works join its turn in ACP v2 (`steer`), else they wait. State and timing are in `AppModel` (`directLine`).
  Step by step: `docs/DIRECT_LINE.md`; keep it current.
- **The voice model knows what projects are busy with:** `project_state` notes (task, status, current step), so it can say
  something true while the app is still working on the answer.
- **Prompts (D38):** only the rule texts reach models — `commands.md`, `voice.md` and, for the decision model,
  `conversation.md` (D46), `direct.md` and `calls.md` (D50) — in English; models answer in the user's language. Context and mid-session messages are
  JSON data (`CommandPrompt.contextJSON`, `VoiceEvent`, `ConversationChoiceQuestion`);
  no natural-language instructions to a model live in code. User edits live in the `prompts` table (synced);
  `BLU_PROMPTS_DIR` points the built-in texts at a folder on disk for development and evals.
- **MCP per project (D35):** `ProjectSettings.mcpServers` go to the agent when a session is opened or restored; secret
  values are in the Keychain (`<bundle id>.mcp`, account `<project>/<server>/<NAME>`), never in synced settings.
- **ACP versions (D49):** the agent picks v1 or v2 in the handshake; v2 is asked for only with the setting on. Apart
  from the toggle, nothing outside `blu/Agents` knows the version.
- **Approval rules (D36):** "always allow similar" / a whole MCP server / everything, stored per project; covered
  requests are approved by the orchestrator without asking.
- **Storage:** `~/Library/Application Support/blu/` (dev: `blu.dev/`; `blobs.sqlite`, `Worktrees/`, `models.json`); projects and prompts sync through CloudKit
  when the app is signed with a container; folders, tasks and paths are local. The OpenAI key is in the Keychain
  (`<bundle id>.openai`), the optional Gemini one too (`<bundle id>.gemini`).
- **Logs:** subsystem = the bundle identifier (`art.shaburov.blu`, `art.shaburov.blu.dev`; `BEGINSWITH "art.shaburov.blu"` for both), categories `voice`, `commands`, `prompts`, `models`, `agents`.

## Related repositories

- [Savoia](https://github.com/artipop/savoia) (a browser) — origin of the ACP client, the MCP server definition shape and many conventions.
- `../kaiten` — the user's own Kaiten MCP app (an MCP App with a window, used by Savoia).

## Where things stand

Stages 0–3 are done: storage, floating blobs, text and voice addressing (GPT-Live), project folders and worktrees,
parallel conversations, Codex and Claude over ACP, MCP per project, approval rules, voice scenarios with test
profiles and test plans, editable prompts, localization (English by default, D39), the model list from providers
(D40), evals (D41), separate dev and release apps (D44), Gemini Live next to GPT-Live (D48, not checked live yet). Being tried: the conversation choice by a decision model
(D46, a toggle, off by default), ACP v2 (D49, a toggle, off by default) and the direct line (D50, a toggle, off by default). Next: more voice providers — see `docs/ROADMAP.md`.

Branch: `main`, the working branch everything goes into; the remote is `origin` (`github.com/artipop/blu`). A push to
`main` that touches `site/` publishes the site (`.github/workflows/pages.yml`).
