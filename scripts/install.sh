#!/bin/zsh
# Builds the Release blu and puts it into /Applications (D44). The dev build ("blu dev") is not touched.
# Refuses while the installed blu has tasks in work: replacing it interrupts them.
set -euo pipefail
cd "$(dirname "$0")/.."

db="$HOME/Library/Application Support/blu/blobs.sqlite"
if [[ -f "$db" ]]; then
  busy="$(sqlite3 "$db" "select count(*) from tasks where status in ('running','needsApproval','queued')" 2>/dev/null || echo 0)"
  if [[ "$busy" != 0 && "${1:-}" != --force ]]; then
    echo "blu has $busy task(s) in work; finish them or run with --force." >&2
    exit 1
  fi
fi

xcodebuild build -project blu.xcodeproj -scheme blu -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build/release -quiet

osascript -e 'quit app id "art.shaburov.blu"' 2>/dev/null || true
while pgrep -f '/Applications/blu.app/Contents/MacOS/blu' >/dev/null; do sleep 0.5; done
rm -rf /Applications/blu.app
ditto build/release/Build/Products/Release/blu.app /Applications/blu.app
open /Applications/blu.app
echo "Installed /Applications/blu.app"
