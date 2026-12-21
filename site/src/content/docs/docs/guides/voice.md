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

## Talking to one blob directly

An experiment, off by default: **Settings ▸ Voice ▸ Talk to a blob directly**. Call a blob ("Hi, Blue") or give it a
task, and from then on you are talking to it: your words go to its agent exactly as you said them, and the blob
answers for itself, starting to speak while it is still working. While you talk, its label has a waveform and an outline in its color.

The conversation ends when you say goodbye, or after two minutes of silence; the time the agent works doesn't count.
Turning to another blob ("Red, what's up?") moves the conversation there. "Be quiet", "stop the task" and "show the
result" work as usual. Permission requests are still answered with the buttons in the blob's panel.

You can also talk while the agent is working: with [ACP v2](/docs/guides/agents/#protocol-version) turned on, it hears
your words between its steps. In v1 they wait until it finishes.

**Quicker answers in a direct conversation**, right below the switch, makes the agent think less about what you say to
it directly, tasks included. In other work it thinks as usual. Off by default.

Typed commands are not affected. A small OpenAI decision model tells whether a phrase is for the blob, so your key
needs access to the Decisions API; without it phrases go through command parsing as usual.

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
