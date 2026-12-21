---
title: Prompts
description: The rules the models follow, and how to edit them.
sidebar:
  order: 3
---

The models get only rule texts; everything else — the projects, positions, conversations — is passed as JSON data.

| Prompt | Used by |
|---|---|
| **Command parsing** | the model that works out who you mean and what to do |
| **Voice** | the realtime voice model |
| **Conversation** | the experimental decision model |
| **Direct conversation** | the decision model that tells whom a phrase is for while you talk to a blob directly |
| **Calling a blob** | the decision model that tells when a phrase only calls a blob, so that it answers at once |

The built-in texts are in English (models follow English rules best); the models answer in your language.

## Editing

**Settings ▸ Prompts**: edit a text, compare it with the default, or **Reset to default…**. An edit applies right
away (the voice prompt on its next connect) and syncs through iCloud when sync is available.

When an app update changes a built-in text, blu merges the change into your edit. On a conflict your edit stays as
it was and is marked for a look: choose **Keep mine** or use the default.

:::caution
A broken prompt can't break the app — the answer's format is fixed by a schema — but it can make blu misunderstand
you. Reset to default if commands start going astray.
:::
