---
title: Voice
description: Talking to blobs out loud with GPT-Live or Gemini Live.
sidebar:
  order: 2
---

blu's voice is a realtime model: OpenAI GPT-Live, or Google Gemini Live if you pick it. It listens, hands what you said
to blu, and speaks the blobs' answers and the outcome of every task.

## Turning it on

- **⌥⇧Space**, the microphone button in the command bar, or the menu bar menu.
- The menu bar icon shows when the microphone is listening.
- The microphone is on only when you turn it on. Audio is never saved.

Echo cancellation lets you talk without headphones: the model doesn't hear itself.

## Picking the voice model

GPT-Live works with the same OpenAI key as everything else and is the default. To use Gemini Live:

1. Add a Gemini key in **Settings ▸ Voice** (create one in Google AI Studio).
2. Pick `gemini-live-1` in **Settings ▸ Models ▸ Voice**.

The choice applies the next time you turn the voice on. Commands are still parsed by an OpenAI model, so the OpenAI key
stays necessary. On Gemini's free tier Google may use what you say to improve its products; on the paid tier it doesn't.

## Push-to-talk

**Settings ▸ Voice ▸ Talk while holding a key** makes ⌥⇧Space a walkie-talkie: blu hears you only while the keys are
held. Pressing it while the voice is off turns the voice on.

## Talking

Talk the way you'd type: "Blue, make a menu", "Bot, what's up?". The addressed blob answers with an "oop-oop" right
away, the voice confirms, and when the task ends it tells you the outcome by itself — including permission requests
and errors.

## Interrupting, silencing, cancelling

These are three different things:

| | What happens |
|---|---|
| You start talking over the voice | it stops at once and listens; agents keep working |
| "Be quiet", "hush" | the voice goes silent; agents keep working |
| "Stop the task" | the agent's task is cancelled |

## When things go wrong

Without a key or network the voice shows the reason, and text commands keep working. A dropped connection is
retried a few times on its own; tasks never depend on the voice.
