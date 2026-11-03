# Next (after Stage 3)

The user's list as of 2026-10-29. The order is not final; the decisions on each item are in `DECISIONS.md`.

1. ~~**Project folders.**~~ Done (D28, D29): the main and linked folders (ACP `additionalDirectories`), a git
   worktree with a `blu/…` branch per conversation; several conversations with the agent in a project, in parallel
   in git (D34). Next: merging the branch by voice ("merge it"), parallel tasks in one project through worktrees,
   worktrees for linked folders that are repositories.
2. ~~**Addressing.**~~ Done (D30, D32): an LLM (OpenAI) parses the commands: the name in any grammatical case, the
   color, the place on the screen ("top left", "the one on the right"), answers to the agent's questions.
3. **Media generation.** APIs for images, video, later music.
4. **A window under the blob.** Partly done (D37): the blob scatters (liquid or a flock) around a WKWebView with
   the result. Next: a terminal (libghostty), images, diffs; running the preview command (a dev server);
   scattering by itself when the result is ready (a setting).
5. **Full-screen blobs.** Partly done (D37): the stage takes about three quarters of the screen. Next: a size that
   fits the task, the blob style in the main window (only liquid there for now).
6. **Computer use and/or browser use.**
7. **On-device command parsing: Apple Intelligence** (Foundation Models, generation by schema). This is one more
   implementation of `LanguageModel` (D32). Check Russian, the quality on live transcripts
   (`LiveCommandParsingTests`) and the latency. OpenAI answers in about 3 s now, about 2 s of which is the network.
   A variant "on the device, and OpenAI when unsure" is possible too.
8. **Locks for folders without git** (to think about). In a plain folder a project runs one task at a time now
   (D34). Parallel conversations could be allowed with a lock: per file, per subfolder or "everyone reads, writes
   take turns".
9. ~~**The list of models from the server, not in code.**~~ Done (D40): models come from `GET /v1/models`
   (cached, refreshed in the background), Settings ▸ Models picks the parsing and the voice model, the default is
   the first fresh model from a short list chosen by evals (`gpt-6.1-terra` now), and tests and cassettes take
   the picked model. Next: the on-device model's provider together with item 7; the prices of new models for the
   evals.
10. **Other voice providers (next up).** The voice is only GPT-Live now (`GPTLiveVoiceSession`). Try Grok (the
   xAI voice realtime API), Gemini Live, the Qwen realtime model (Omni) and ElevenLabs (their realtime agents).
   Check what exactly is available and under which names at the time of the work. Each is its own `VoiceSession`
   implementation, with the provider and the voice picked in the settings. GPT-Live delegates to the app with
   client delegation, the others with a tool call (function calling); the "delegating the user's words" event
   should become common. The voice prompt and the events (D38) no longer depend on the provider. Compare by evals:
   understanding Russian speech, latency to the first sound, interruption, price per minute. The eval (D41,
   `evals/README.md`) has a place for it: a voice suite over the same report, with `first_audio_ms`, `barge_in_ms`
   and cost as metrics.
11. ~~**Localization.**~~ Done (D39): English is the source language of everything, Russian is a localization of
   the UI, and the voice and command language is a setting of its own. Next: more English scenarios from real
   sessions; a language hint for speech recognition once GPT-Live (or another provider) has one.

12. **Conversation choice by a decision model (being tried).** D46: OpenAI Decisions picks the conversation with
   probabilities instead of the parser's word, and a close call becomes a question. Behind a toggle in
   Settings ▸ Models, off by default. On the scenarios the current parser makes no conversation mistakes, so the
   gain is only seen with weaker parsers. Next: use it on real tasks and look at the `conversation differs` lines
   of the `commands` log; turn the disagreements into scenarios from real sessions; then decide the default. If it
   becomes the default, consider taking the conversation out of the parser's prompt and schema altogether.

## From the spec, not done yet

Worth doing before the list above or along with it:

- **Signing with a developer team.** Removes the Keychain prompt after every rebuild and opens iCloud sync (D6,
  D25). A small task that gets in the way every day.
- **Refinements mid-turn** (spec §5, §7). "No, change the sidebar instead" now waits in the queue until the task
  ends: ACP has no steering (D7). The spec wants `codex app-server` with `turn/steer` and `turn/interrupt`. It shows
  with the voice.
- **Running the §14 acceptance tests by voice.** Automated tests cover them; only the "Blue, make a menu" scenario
  has been checked live.
- **The shader listens to sound** (§11). The loudness of the model's and the user's voice doesn't affect the blobs
  yet. A load check in Instruments isn't done either.

Goes into items 4–5 of the list above:

- **Stage 4, artifacts** (§10). A WKWebView preview with a configurable dev server command, an image viewer, a diff
  with the list of files and a summary. The "Lantern, show the result" scenario.
- **Stage 5, terminal** (§4). libghostty instead of the system Terminal.

Can wait: the first-launch screen (§4): picking the agent, signing in, the first folder. The project editor and the
"Sign in in Terminal" button replace it for now.

## Watching: ACP v2 (a draft since 2026-07-20)

We stay on v1 for now: v2 is off by default, and its authors advise against turning it on until the draft settles.

- **Refinements mid-turn.** v2 doesn't have them. `session/prompt` now only confirms that the message was accepted,
  which lays the ground for the future. The `session/inject` proposal with the `queue` and `steer` modes
  ([#1220](https://github.com/agentclientprotocol/agent-client-protocol/discussions/1220)): once it is accepted,
  refinements will work for all agents. Until then, cancel the turn and send a new request into the same session,
  and for Codex, `codex app-server` with `turn/steer`.
- **We build in the spirit of v2, so that the move comes down to replacing the layer that talks to the agent:**
  - the `running` / `requires_action` / `idle` states with a stop reason (`cancelled` confirms a cancel);
  - diffs as `git_patch` plus structural changes: add, delete, move;
  - a permission request with a clear command and folder (`subject`: `command` with `cwd`).
- **Useful later:**
  - `session/resume` and `session/list`: continuing a conversation with the agent after the app restarts;
  - the agent's display-only terminals (`terminal_update`, `terminal_output_chunk`), for the "window under the
    blob";
  - remote connections (HTTP, WebSocket), for agents not on this Mac.
- **We lose nothing.** We never gave agents our own `fs/*` and `terminal/*`, and v2 removed them.

Sources: [announcement](https://agentclientprotocol.com/announcements/acp-v2-draft),
[v2 overview](https://agentclientprotocol.com/rfds/v2/overview.md),
[migration](https://agentclientprotocol.com/protocol/v2/migration),
[prompt RFD](https://agentclientprotocol.com/rfds/v2/prompt).

## An idea for the future: our own Node-compatible runtime on JavaScriptCore

A fantasy for now. The ACP adapters (`codex-acp`, `claude-agent-acp`) are installed with npm, so the user needs
Node. Instead, we could embed our own Swift runtime on top of JavaScriptCore with Node-compatible modules. The author
of the idea already has sketches of `fs`.

What it would take:
- the Node APIs the adapters and agents really use: `fs`, `path`, `child_process` (launching `codex` and
  `claude`), `stream`, `events`, `process`, `net`/`http`;
- a module loader: CommonJS, ESM, `node_modules`;
- shipping the adapters inside the app.

First, collect the list of Node modules the adapters actually call and check whether a trimmed set would do.

Current state: the `main` branch: floating blobs (the main mode), the voice through GPT-Live 1 with client
delegation, Codex/Claude over ACP, SQLite. Postponed from the spec: Stage 4 (artifacts: WKWebView, images, diffs;
largely the same as items 4–5), Stage 5 (libghostty), iCloud sync (needs signing).
