# Before the first release to other users

Until then blu has one user and no compatibility with old data (see `AGENTS.md` ▸ Rules). Add items here as they come
up instead of writing legacy code now.

## Data and code

- [ ] Squash the database migrations (`AppDatabase.migrate`: v1…v4 and later) into one initial schema; drop the
      migration tests that only check upgrades between pre-release versions. From here on migrations are forward-only
      and must keep users' data.
- [ ] Drop the "no compatibility with old data" rule from `AGENTS.md` and the memory: from now on renames and format
      changes need migrations.
- [ ] Review stored formats that will be hard to change later: `ProjectSettings` JSON, `TaskWorkspace`, transcripts,
      `models.json`, Keychain service and account names (`art.shaburov.blu.openai`, `art.shaburov.blu.mcp`).
- [ ] Decide what the mock agent and its "test mode" become for a new user (hidden, a demo, or removed).
- [ ] Development switches (`BLU_PROMPTS_DIR`) are harmless or ignored in release builds.

## Build and distribution

- [ ] Signing with a Developer ID, hardened runtime, notarization; a stable signature so the Keychain and the microphone
      don't ask again after every update.
- [ ] An iCloud container for CloudKit sync (D5, D6) and a check of the CloudKit schema in production.
- [ ] Updates (e.g. Sparkle) and how built-in prompts merge into users' edits on update (D38).
- [ ] Version numbers (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`).

## Product

- [ ] First launch: the OpenAI key, the microphone, the agents (Claude, Codex) installed and logged in.
- [ ] Localization reviewed (`Localizable.xcstrings`, `InfoPlist.xcstrings`), the microphone usage text.
- [ ] Privacy: what goes to OpenAI and the agents, what is stored locally and synced.
