---
title: Conversations and the queue
description: How blu decides between continuing a conversation and starting a new one, and what runs in parallel.
sidebar:
  order: 4
---

A project keeps several **conversations** with its agent. Each conversation is one agent session (and, with
worktrees, one working copy): the agent sees its whole history.

## New or the same?

The command parser decides where each phrase goes:

- **continue** — an answer to the agent's question, a refinement, more of the same work;
- **new** — another goal or another part of the project ("separately: …" makes it explicit);
- **an older conversation** — "about the version, the first one", "cancel the README one".

The same choice applies to a status, a refinement or a cancel. A cancel that names no conversation stops the task
started last.

## What runs in parallel

| Main folder | Worktrees | Conversations |
|---|---|---|
| a git repository | on | run in parallel, each in its own working copy |
| a git repository | off | one task at a time, the rest queued |
| a plain folder | — | one task at a time, the rest queued |

When several conversations run at once, small **satellites** circle the blob, one per conversation: a white ring is
working, yellow is waiting for permission, dim is queued. The voice names the conversation when there's more than
one.

## Refinements mid-turn

"No, change the sidebar instead" while the agent is still working reaches it right away if the agent works over
[ACP v2](/docs/guides/agents/#protocol-version). Otherwise it waits and goes to the agent as soon as its current turn ends.

## Experimental: the decision model

**Settings ▸ Models** has an experimental switch: a separate decision model picks the conversation with
probabilities, and when two conversations are about equally likely, blu asks you instead of picking. Off by default.
