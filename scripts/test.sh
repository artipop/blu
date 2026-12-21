#!/bin/zsh
# Test profiles. Live ones spend OpenAI / Claude quota and are never part of the default run.
#
#   scripts/test.sh            fast: every unit test + voice scenarios replayed from cassettes (offline)
#   scripts/test.sh scenarios  only the voice scenarios, replayed
#   scripts/test.sh parser     voice scenarios + parser checks against the real OpenAI model
#   scripts/test.sh record     like parser, and rewrite bluTests/Scenarios/Cassettes/*.json
#   scripts/test.sh claude     the realAgent scenarios with the real Claude over ACP (needs claude-agent-acp + login)
#   scripts/test.sh live       everything live: parser, voice, agents
#   scripts/test.sh eval       voice scenarios N times on models × prompt versions, a report in evals/runs (evals/README.md)
#       --runs 5  --models gpt-a,gpt-b  --prompts builtin,evals/prompts/<variant>  --scenarios a,b
#       --max-drop 0.05  --parallel 4  --accept (the run becomes evals/scenarios-baseline.*)
#       --choosers parser,afterParse,concurrent  --ask-margin 0.3   the conversation choice (D46)
#
#   BLU_COMMAND_MODEL=gpt-… scripts/test.sh record   the live runs and cassettes on another model
#
# Extra arguments go to xcodebuild, e.g. scripts/test.sh scenarios -quiet
set -euo pipefail
cd "$(dirname "$0")/.."

profile="${1:-fast}"
[[ $# -gt 0 ]] && shift
# Each profile is a test plan in TestPlans/ (the same choice in Xcode: Product ▸ Test Plan). A plan holds the tests
# it runs, its environment (BLU_LIVE_*, BLU_EVAL), the English UI and no coverage; here only per-run options are added.
# A plan runs every test (the live ones are off without their variables); the profiles narrow it down for speed.
only=()
case "$profile" in
  fast) plan=Fast ;;
  scenarios) plan=Fast; only=(-only-testing:bluTests/VoiceScenarioTests) ;;
  parser) plan=Parser; only=(-only-testing:bluTests/VoiceScenarioTests -only-testing:bluTests/LiveCommandParsingTests -only-testing:bluTests/LiveDirectLineTests) ;;
  record) plan=Record; only=(-only-testing:bluTests/VoiceScenarioTests) ;;
  claude) plan=Claude; only=('-only-testing:bluTests/VoiceScenarioTests/scenarioWithClaude(_:)') ;;
  live) plan=Live ;;
  eval) plan=Evals; only=(-only-testing:bluTests/ScenarioEvalTests) ;;
  *) echo "Profiles: fast scenarios parser record claude live eval" >&2; exit 2 ;;
esac
envs=()
if [[ "$profile" == eval ]]; then
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --runs) envs+=(TEST_RUNNER_BLU_EVAL_RUNS="$2"); shift 2 ;;
      --models) envs+=(TEST_RUNNER_BLU_EVAL_MODELS="$2"); shift 2 ;;
      --prompts) envs+=(TEST_RUNNER_BLU_EVAL_PROMPTS="$2"); shift 2 ;;
      --scenarios) envs+=(TEST_RUNNER_BLU_EVAL_SCENARIOS="$2"); shift 2 ;;
      --max-drop) envs+=(TEST_RUNNER_BLU_EVAL_MAX_DROP="$2"); shift 2 ;;
      --parallel) envs+=(TEST_RUNNER_BLU_EVAL_PARALLEL="$2"); shift 2 ;;
      --accept) envs+=(TEST_RUNNER_BLU_EVAL_ACCEPT=1); shift ;;
      --choosers) envs+=(TEST_RUNNER_BLU_EVAL_CHOOSERS="$2"); shift 2 ;;
      --ask-margin) envs+=(TEST_RUNNER_BLU_EVAL_ASK_MARGIN="$2"); shift 2 ;;
      *) break ;;
    esac
  done
fi

# The models of live runs and recordings: BLU_COMMAND_MODEL / BLU_VOICE_MODEL / BLU_DECISIONS_MODEL, else the ones picked in the app's
# Settings ▸ Models, else "automatic" over the app's cached model list (bluTests/TestModels.swift, D40).
for name in BLU_COMMAND_MODEL BLU_VOICE_MODEL BLU_DECISIONS_MODEL; do
  if [[ -n "${(P)name:-}" ]]; then envs+=("TEST_RUNNER_$name=${(P)name}"); fi
done

# The OpenAI key for live profiles: OPENAI_API_KEY, else API_KEY / OPENAI_API_KEY from .env. The test runner sees
# only TEST_RUNNER_ variables, so the key goes through as one either way.
if [[ "$profile" != fast && "$profile" != scenarios ]]; then
  key="${OPENAI_API_KEY:-}"
  if [[ -z "$key" && -f .env ]]; then
    key="$(grep -E '^(OPENAI_API_KEY|API_KEY)=' .env | head -1 | cut -d= -f2- | tr -d "\"' ")"
  fi
  [[ -n "$key" ]] && envs+=(TEST_RUNNER_OPENAI_API_KEY="$key")
  # Only a Gemini voice model needs this one (BLU_VOICE_MODEL=gemini-…); the test reads .env itself.
  [[ -n "${GEMINI_API_KEY:-}" ]] && envs+=(TEST_RUNNER_GEMINI_API_KEY="$GEMINI_API_KEY")
fi

started="$(mktemp)"
code=0
env "${envs[@]}" xcodebuild -project blu.xcodeproj -scheme blu -testPlan "$plan" -destination 'platform=macOS' \
  test "${only[@]}" "$@" 2>&1 \
  | grep -vE "remoteObjectProxy|Process Instance Registry" || code=$?

# The eval's report, if this run wrote one (a regression fails the run, the report says which).
if [[ "$profile" == eval ]]; then
  report="$(find evals/runs -name 'scenarios-*.md' -newer "$started" 2>/dev/null | sort | tail -1)"
  [[ -n "$report" ]] && { echo; echo "── $report"; cat "$report"; }
fi
rm -f "$started"
exit $code
