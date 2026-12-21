---
title: Data and privacy
description: What blu stores, where, and what leaves your Mac.
sidebar:
  order: 4
---

## On your Mac

| What | Where |
|---|---|
| projects, tasks, conversations | `~/Library/Application Support/blu/blobs.sqlite` |
| agent working copies | `~/Library/Application Support/blu/Worktrees/` |
| the OpenAI and Gemini keys, MCP secrets | the macOS Keychain |

The development build (**blu dev**) keeps all of this separately, in `blu.dev/` and its own Keychain items.

## What goes to OpenAI

For parsing a command and for the voice: your utterance, the projects' names, aliases and colors, the blobs' places
in words, short task statuses and the recent lines of the conversation. Audio streams to the voice model while the
microphone is on and is **never saved**. Requests are sent with storage off.

If you pick Gemini Live for the voice, the audio and the voice's part of this data go to Google instead; commands are
still parsed by OpenAI.

## What goes to the agents

The task text, the folders, and the project's MCP servers. The agents (Claude, Codex) work under your own accounts
and terms; blu never reads their tokens.

## iCloud

Projects and prompts can sync through iCloud when the app is signed with an iCloud container. Folders, tasks, paths
and secrets stay on the Mac.
