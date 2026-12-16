#!/bin/zsh
# Build Prompt Dadi.app and install it to ~/Applications.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release
APP="build/Prompt Dadi.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PromptDadi "$APP/Contents/MacOS/PromptDadi"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
if [[ "${1:-}" == "--install" ]]; then
  pkill -x PromptDadi 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/"Prompt Dadi.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"Prompt Dadi.app"
  echo "Installed and launched ~/Applications/Prompt Dadi.app"
else
  echo "Built $APP"
fi
