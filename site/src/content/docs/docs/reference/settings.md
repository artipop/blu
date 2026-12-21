---
title: Settings
description: What each settings tab holds.
sidebar:
  order: 2
---

Open with **⌘,**.

## Voice

- The **OpenAI key** (stored in the Keychain). It's also used for command parsing.
- The **Gemini key** (optional, also in the Keychain). It adds Gemini Live to the voice models.
- **Voice and command language** — "Same as system" or a specific language. It's a hint for the models; the UI
  language follows the system.
- **Talk while holding a key** — push-to-talk on ⌥⇧Space.
- **Talk to a blob directly** — keep talking to the blob you called, without the dispatcher in between (experimental,
  off by default). See [Voice](/docs/guides/voice/#talking-to-one-blob-directly).
- **Quicker answers in a direct conversation** — the agent thinks less about what you say to it directly (off by default).

## General

- **Floating blobs** — blobs above all apps (the default) or only in the main window.
- **Blob style** — Liquid or Murmuration.
- **ACP v2 (preview)** — talk to the agents in the next version of their protocol, if they support it (off by
  default). See [Coding agents](/docs/guides/agents/#protocol-version).

## Models

- The model for **command parsing** and for the **voice**, from the providers' current lists. "Automatic" picks the
  first fresh model from a short list chosen by evaluations.
- The experimental **decision model** for picking the conversation (off by default).

## Prompts

The rules the models follow, editable. See [Prompts](/docs/reference/prompts/).

## Project editor

Per project: name, aliases, color, agent, main and linked folders, **A git worktree for every task**, **Preview
address**, **MCP servers**, **Allowed without asking**.
