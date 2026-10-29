#!/bin/zsh
# Test profiles. Live ones spend OpenAI / Claude quota and are never part of the default run.
#
#   scripts/test.sh            fast: every unit test + voice scenarios replayed from cassettes (offline)
#   scripts/test.sh scenarios  only the voice scenarios, replayed
#   scripts/test.sh parser     voice scenarios + parser checks against the real OpenAI model
#   scripts/test.sh record     like parser, and rewrite bluTests/Scenarios/Cassettes/*.json
#   scripts/test.sh claude     the realAgent scenarios with the real Claude over ACP (needs claude-agent-acp + login)
#   scripts/test.sh live       everything live: parser, voice, agents
#
# Extra arguments go to xcodebuild, e.g. scripts/test.sh scenarios -quiet
set -euo pipefail
cd "$(dirname "$0")/.."

profile="${1:-fast}"
[[ $# -gt 0 ]] && shift
only=()
envs=()
case "$profile" in
  fast) ;;
  scenarios) only=(-only-testing:bluTests/VoiceScenarioTests) ;;
  parser) envs=(TEST_RUNNER_BLU_LIVE_PARSER=1)
          only=(-only-testing:bluTests/VoiceScenarioTests -only-testing:bluTests/LiveCommandParsingTests) ;;
  record) envs=(TEST_RUNNER_BLU_LIVE_PARSER=1 TEST_RUNNER_BLU_RECORD=1)
          only=(-only-testing:bluTests/VoiceScenarioTests) ;;
  claude) envs=(TEST_RUNNER_BLU_LIVE_CLAUDE=1)
          only=('-only-testing:bluTests/VoiceScenarioTests/scenarioWithClaude(_:)') ;;
  live) envs=(TEST_RUNNER_BLU_LIVE_PARSER=1 TEST_RUNNER_BLU_LIVE_CLAUDE=1 TEST_RUNNER_BLU_LIVE_AGENTS=1
              TEST_RUNNER_BLU_LIVE_VOICE=1) ;;
  *) echo "Profiles: fast scenarios parser record claude live" >&2; exit 2 ;;
esac

# The OpenAI key for live profiles: OPENAI_API_KEY, else API_KEY / OPENAI_API_KEY from .env.
if [[ "$profile" != fast && "$profile" != scenarios && -z "${OPENAI_API_KEY:-}" && -f .env ]]; then
  key="$(grep -E '^(OPENAI_API_KEY|API_KEY)=' .env | head -1 | cut -d= -f2- | tr -d "\"' ")"
  [[ -n "$key" ]] && envs+=(TEST_RUNNER_OPENAI_API_KEY="$key")
fi

# English UI whatever the system language: tests check the app's own words in the source language.
env "${envs[@]}" xcodebuild -project blu.xcodeproj -scheme blu -destination 'platform=macOS' -testLanguage en -testRegion US \
  test "${only[@]}" "$@" 2>&1 \
  | grep -vE "remoteObjectProxy|Process Instance Registry"
