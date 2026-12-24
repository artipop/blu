# The direct line: from calling a blob to hearing its answer

How a spoken conversation with one blob works, step by step. This is a description of the code; why it was built this
way, with the measurements, is in [DECISIONS.md](DECISIONS.md) (D50). It is an experiment behind **Settings ▸ Voice ▸
Talk to a blob directly**, off by default.

## The short version

1. You call a blob: "Hi, Blue". The app recognizes the call, opens a *direct line* to it and gets its agent ready.
2. From then on your words go to that agent exactly as you said them. Before each phrase is sent, a small model checks
   that it really is for this blob.
3. The agent's answer is spoken while it is still being written.
4. The line closes when you say goodbye or after two minutes of silence. Turning to another blob moves it there.

## Who takes part

| who | what it does | what it doesn't do |
|---|---|---|
| **Live model** (GPT-Live or Gemini Live) | hears you, tells when a phrase is over, speaks | decides nothing about the projects and does no work |
| **App** (`AppModel`) | keeps the line, sends words where they belong | doesn't interpret text itself |
| **Decision model** (OpenAI Decisions) | answers one closed question about a phrase | generates no text |
| **Command parser** (an LLM) | the usual way: who, what, which conversation | isn't asked about words meant for the blob on the line |
| **Agent** (Claude or Codex over ACP) | the work and the answers | doesn't know that it is being spoken aloud |

```mermaid
sequenceDiagram
    actor U as You
    participant L as Live model
    participant A as App
    participant D as Decision model
    participant P as Command parser
    participant G as Agent
    U->>L: "Hi, Blue"
    L->>A: delegation + transcript
    par asked at the same time
        A->>D: does this only call a project?
    and
        A->>P: parse the command
    end
    D-->>A: Blue, 0.87
    A->>L: direct_line_opened, "Listening"
    A->>G: prepare: start the process, open the session
    L-->>U: "I'm listening"
    U->>L: "What is it written in?"
    L->>A: delegation + transcript
    A->>D: partner, app or end?
    D-->>A: partner
    A->>G: the words as they were said
    G-->>A: words as they are written
    A->>L: project_says
    L-->>U: speaks for the project
    G-->>A: done
    A->>L: task_completed: what is left to say
```

## 1. Choosing the blob

The live model hands over ("delegates") every phrase. The app waits 0.25 s for the last words of the transcript, then,
with no line open, asks two models **at the same time**:

- the decision model, with the rules in `calls.md`: does the phrase do nothing but call one project, by name, alias, color
  or place? A "yes" counts from a probability of 0.6;
- the command parser, as for any command.

What happens next depends on who has something to say first:

| the phrase | the result |
|---|---|
| a sure call: "Hi, Blue", "Lantern, are you there?" | the line opens at once and the parser's answer is not waited for |
| a task or a question: "Blue, fix the menu" | the parser's command runs, and the line opens to that project |
| the project is clear, the request isn't: "Red, come on" | the line opens, and the blob itself asks what you want |
| the project isn't clear | no line; the app asks which project you mean |

A missed call isn't an error, only a slower way: it goes through the parser. A false call would swallow a request, hence the
threshold.

"Be quiet" and "collapse" don't open a line. Neither do typed commands.

## 2. The line is open

`AppModel.directLine` holds the project and its agent conversation. When it opens:

- the blob's label gets a waveform and an outline in the blob's color;
- the live model gets `direct_line_opened` and from then on speaks as the project, in the first person;
- if you only called the blob, its agent **gets ready** (`AgentAdapter.prepare`): the process starts, and the conversation's
  session is restored or a spare one is opened. The first question doesn't pay for the launch. No worktree is made for a
  mere hello.

## 3. Whom each next phrase is for

Every phrase goes to the decision model with the rules in `direct.md`. It sees the phrase, the partner (its names, place, latest
task and answer, whether it is working), the other projects and the last few lines of the talk. There are three answers:

| answer | when | what the app does |
|---|---|---|
| `partner` | a request, a question, an answer, small talk | sends the words to the agent as they are |
| `app` | another project is called, "be quiet", "stop the task", "show the result", "is it done yet?" while it works | the usual way through the parser; if it addresses another project, the line moves there |
| `end` | a goodbye, "that's all for now" | closes the line |

If the decision fails (no access, a timeout, a refusal), or the app has just asked you to choose between projects or
conversations, the phrase goes to the parser.

## 4. The words reach the agent

- **The agent is free:** the words become the conversation's next task, in the same agent session. The live model gets a silent
  `sent_to_project` and waits.
- **The agent is working, ACP v2:** the words join the running turn (`ACPClient.join`). Claude and Codex take them in after
  the current step, so "say pear instead of apple" changes the work already going on.
- **The agent is working, ACP v1:** the words wait and start as the next task.
- **The agent said it would take them and didn't:** they aren't lost, they become the next task once the turn completes.

With **Quicker answers in a direct conversation** on, the agent's thinking level goes down to `low` for a new task sent
from the line and back to the usual one right after it.

## 5. The answer is spoken

- The agent's words arrive as it writes them. `SpokenAnswer` cuts them into whole sentences without markup and passes them on as
  `project_says`: the first piece as soon as there is a sentence, later ones in larger portions.
- When the work is done, `task_completed` carries only what hasn't been said yet. If everything has been, nothing is said.
- At most 900 characters are told along the way after each phrase of yours; of the rest of a longer answer you hear the
  beginning and the end.
- "Be quiet" stops the telling, not the work.

**Meanwhile** the live model knows what every project is busy with: silent `project_state` notes give it the task, the status and the
current step (at most one step in 10 s). So instead of "one moment" it can say "Red is adding the dark theme, let me
ask how far it is". This works without a direct line too. The answer itself always has to come from the app or the agent.

## 6. The end

The line closes:

- on a goodbye;
- after two minutes with no words from either side. While the agent works or waits for a permission, the line stays open;
  the end of the work starts the count anew;
- when the project is deleted, or at the next phrase after the setting is turned off.

If the voice connection drops, the new session is told about the open line and goes on with it.

## Where the time goes

Live runs on 2026-12-21: gpt-live-1.2, Claude over ACP v2, quicker answers on, synthesized Russian speech. The log counts from the
moment the transcript of your last word arrives to the first word of the answer, so by ear the wait is somewhat longer.

| | typically |
|---|---|
| a call: "Lantern, hi" | 1.2 to 1.3 s |
| a question without tools | 2.8 to 2.9 s |
| a question with a file to read | 7.6 to 8.5 s, most of it the agent's work |

Where 2.9 s of one question without tools went:

| | |
|---|---|
| GPT-Live hands the phrase over | 0.1 s (in another run it took 1.3 s) |
| waiting for the last words of the transcript | 0.25 s |
| the decision whom it is for | 0.4 s |
| the agent, up to the first sentence | 0.9 s |
| GPT-Live starts to speak | 1.3 s |

## Known weak spots

- Calls by place ("the one on the right, can you hear me?") are often taken for the wrong blob. Names, aliases and
  colors work better.
- The live model sometimes answers from what it has just heard before handing the phrase over. In one run that delayed the project's
  answer to 10 s.
- Permission requests are answered with the buttons in the blob's panel, not by voice.
- Not checked live with Gemini Live. Words joining Codex's work were checked on the protocol only, not by voice.

## When something goes wrong

```sh
/usr/bin/log show --last 10m --info --predicate \
  'subsystem == "art.shaburov.blu.dev" AND (category == "voice" OR category == "commands")'
```

| line | what it tells |
|---|---|
| `delegated words: …` | what the app got from the voice; if the words are wrong here, it was the recognition |
| `call? «…» p1=0.55 … other=0.37` | how sure the model was that a project was called |
| `called «…» → Lantern` | the quick way was taken |
| `parsed «…» → … [Lantern]` | the parser's way was taken, and what it understood |
| `direct line «…» → partner` | whom a phrase on the open line was for |
| `speech starts: … after the user's words, … after the app's` | the lag, and whether it was before or after the app's answer |

A mock agent only repeats what it is told. For real answers pick Claude or Codex and a folder in the project's settings.

## Where the code is

| what | where |
|---|---|
| the line, its timeout, the race of the two models | `blu/App/AppModel.swift`: `understand`, `handledOnDirectLine`, `openDirectLine`, `keepDirectLine` |
| the two closed questions | `blu/Commands/DirectLine.swift`, rules in `blu/Prompts/calls.md` and `direct.md` |
| how the voice behaves | `blu/Prompts/voice.md`, events in `blu/Voice/VoiceEvent.swift` |
| cutting the answer into pieces | `blu/Voice/SpokenAnswer.swift` |
| getting ready, joining a turn, the thinking level | `blu/Agents/ACPAgentAdapter.swift`, `blu/Agents/ACP/ACPClient.swift`, `ACPv2Session.swift` |
| words that have to wait | `blu/Orchestration/TaskOrchestrator.swift`: `refine`, `canSteer`, `keepForLater` |
| tests | `bluTests/DirectLineTests.swift`, `ACPv2Tests.swift`, live: `LiveVoiceTests.talkToOneBlobDirectly` |

The rule texts can be edited in the app's prompt settings; an edit takes effect from the next phrase, and for the voice from
the next connection.
