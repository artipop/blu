# Evals

Measurements of the voice scenarios (`bluTests/Scenarios`) over many runs, on several models and prompt versions
(D41). The scenarios are the same ones `scripts/test.sh scenarios` replays; here they go through the real model
again and again, and every check of every step is counted instead of failing the test.

An eval measures. It never fits a prompt to a scenario: prompts change only by general rules (AGENTS.md, "Never fit
code or prompts to tests").

## Running

From Xcode: Product ▸ Test Plan ▸ Evals, then ⌘U (5 runs, the default model; change `BLU_EVAL_*` in the plan's
configuration for one run, without committing it). From the terminal:

```sh
scripts/test.sh eval                                   # the default model, the built-in prompt, 5 runs
scripts/test.sh eval --runs 10 --models gpt-a,gpt-b    # two models; the first is the reference
scripts/test.sh eval --prompts builtin,evals/prompts/shorter-rules
scripts/test.sh eval --scenarios my-issues,my-issues-en --runs 3
scripts/test.sh eval --accept                          # the run becomes the baseline
```

| option | default | |
|---|---|---|
| `--runs` | 5 | trials per scenario |
| `--models` | the test model (`TestModels.command()`) | comma-separated; the first is the reference |
| `--prompts` | `builtin` | `builtin` or a folder with `commands.md` (the `BLU_PROMPTS_DIR` layout), relative to the repository |
| `--scenarios` | all | comma-separated scenario names |
| `--max-drop` | 0.05 | allowed drop of the pass rate (a share: 0.05 = 5 points); a larger drop fails only when it is not noise |
| `--parallel` | 4 | trials running at once |
| `--accept` | off | write `scenarios-baseline.json` / `.md` |
| `--choosers` | `parser` | how the conversation is chosen: `parser`, `afterParse`, `concurrent` (D46) |
| `--ask-margin` | the app's default | the decision model's margin under which the app asks; `0` never asks |

It spends OpenAI quota (the key from `OPENAI_API_KEY` or `.env`) and is never part of the default run. The prompt
versions are passed as folders, like `BLU_PROMPTS_DIR`, but read by the eval itself, so several versions compare in
one run. A variant folder needs only the files it changes; for the parser that is `commands.md`. Keep experimental
variants in `evals/prompts/<name>/` (commit one if it is worth discussing) or anywhere outside the repository.

## What is measured

- **Pass rate** per step and overall: a step passes when every one of its checks passes (addressee, intent, task
  created, words in the task text present or absent, new or same conversation, parallel start or queue). Steps marked
  `known` are not hidden: they have a pass rate too, so a known issue that is almost fixed shows. The summary gives
  the rate with and without them.
- **Which checks fail**, how often, a few distinct problems and the task texts that came out.
- **Parse latency**: model time of the step's answered calls, median and p90. **Provider errors** (HTTP errors, timeouts) are retried and counted apart, so an outage doesn't read as a bad prompt.
- **Tokens and price**: input (cached), output, cost from `prices.json`. Check the prices there: they were not taken
  from OpenAI's own page.

## Conversation choice (D46)

`--choosers parser,afterParse,concurrent` runs the same scenarios with different ways of choosing the agent
conversation (`ConversationChooserMode`): the parser's own word, a decision model (OpenAI Decisions,
`TestModels.decisions()`, `BLU_DECISIONS_MODEL`) after the parse, or both at once. Its rules are `conversation.md` of
the prompt version (the built-in one when the folder has none). `--ask-margin` is the margin between the two likeliest
conversations under which the app asks instead of acting; `0` never asks and measures the bare choice.

The report gets a section of its own: over the steps that expect a conversation, how often the parser's word, the
decision model's leader and the final choice were right, how often the app asked, the wall-clock parse time (calls
that run at once count once, unlike *latency*), and for every threshold what it would do — how many steps it asks on,
how many of those would have gone wrong, how many wrong ones it catches, how many of the parser's own mistakes in the
same trial. Pick the threshold from that table, on a run with `--ask-margin 0`. Every sample with its metrics is also
written next to the report (`runs/scenarios-<time>.samples.jsonl`).

## Reports

Every run writes `runs/scenarios-<time>.json` and `.md`; `runs/` is git-ignored (one file per run is noise in history,
and runs of experiments are not the project's state). The committed files are:

- `scenarios-baseline.json` / `.md` — the accepted state: rewritten only on purpose (`--accept`), in the same commit
  as the prompt or model change it measures, so the diff shows what the change did;
- `prices.json` — prices per million tokens.

Each run is compared with:

- **the reference** — the first model and prompt of the same run (a variant against `builtin`, a new model against
  the current one);
- **the baseline** — the same model and prompt label in `scenarios-baseline.json`;
- **the previous run** in `runs/`.

The report lists the overall change and the steps that got better or worse. A drop against the reference or the
baseline fails the profile when it is both over `--max-drop` and unlikely to be noise (a one-sided two-proportion
z-test, p < 0.05); a bigger drop that is within noise is marked as such. The previous run is reported only: it may
have been an experiment. Why: with 75 samples (5 runs) two runs of the same model and prompt differ by about ±5
points, so a bare threshold would fail every sixth run for nothing. The summary gives the 95% interval of each rate.
For a decision (a new model, a prompt change) use `--runs 10` or more; one step moves in steps of `1/runs`, so judge
by the overall rate, not by a single step.

## Making results predictable

- **Network failures are retried.** A network error, 408, 429 or 5xx is retried twice with a pause (the eval
  measures the model and the prompt, not the network); every failed call is still counted in *provider errors*.
- **Checks are about behavior, not wording.** A check says what the app must do: the addressee, a new or the same
  conversation, a parallel start, words the agent's task must keep. `instructionHas: ["to me|my |mine"]` accepts any
  wording for the same meaning. Where two intents lead to the same behavior (with nothing running, `refine` continues
  the conversation like `instruct`), the step checks the behavior and not the label.
- **Scripted steps must land.** `agentAnswers` waits until the agent actually has the task (the orchestrator prepares
  a worktree first) and checks that the task ended; if not, the next step fails with a `setup` check instead of
  silently running in another situation.
- Loosening a check is fine only when the old one tested something the user doesn't care about. A check the model
  fails for a real reason stays, and the step gets `known` (AGENTS.md: no fitting).

## Adding a suite (voice providers, ROADMAP 10)

`bluTests/Evals/EvalReport.swift` knows nothing about parsing: a suite turns one trial into `EvalSample`s (a case id,
checks, metrics), and the aggregation, comparisons, gate and reports are shared. A voice-provider suite would be:

- `EvalConfig.subject` — the provider and its model (`gpt-live-1`, a Grok or Gemini Live model); the prompt — a
  `voice.md` variant;
- a case — a spoken phrase (synthesized with `say` or recorded, like `LiveVoiceTests`) or a scripted exchange;
- checks — the words delegated to the app match the phrase in meaning (the phrase then runs through the parsing
  checks above), the voice spoke the app's reply, it stopped when interrupted;
- metrics — `EvalMetric.firstAudio` (end of speech → first sound), `EvalMetric.bargeIn` (barge-in → silence),
  `EvalMetric.cost` (per minute of audio);
- its own suite name, so `<suite>-baseline.json` is separate.

## promptfoo

Considered as an add-on for comparing models in a browser (D41): the parser's prompt and a phrase with its JSON
situation could be exported as promptfoo tests with assertions on `intent` and `project_ids`. It would cover only the
parse itself: new conversation, parallel start and the task text the agent gets depend on the app's state and are
checked here, in Swift. Not done; if wanted, the export would write the recorded (instructions, input) pairs of a run.
