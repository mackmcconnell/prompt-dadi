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
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Fail before replacing the installed app if the signing identity is unavailable.
identity="${PROMPT_DADI_SIGN_IDENTITY:-Apple Development:}"
codesign --force --sign "$identity" "$APP"
codesign --verify --strict "$APP"
if [[ "${1:-}" == "--install" ]]; then
  installed="$HOME/Applications/Prompt Dadi.app"
  if [[ -d "$installed" ]]; then
    # The original ad hoc build has only a hash, so allow the first migration.
    signing_info=$(codesign -d -r- --verbose=2 "$installed" 2>&1)
    if [[ "$signing_info" != *"Signature=adhoc"* ]]; then
      previous=$(sed -n 's/^designated => //p' <<< "$signing_info")
      [[ -n "$previous" ]] || { echo "Cannot verify installed signing requirement." >&2; exit 1; }
      codesign --verify --strict -R="$previous" "$APP" || {
        echo "Signing identity changed. Keeping the installed app." >&2
        exit 1
      }
    fi
  fi
  pkill -x PromptDadi 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/"Prompt Dadi.app"
  cp -R "$APP" ~/Applications/
  open ~/Applications/"Prompt Dadi.app"
  echo "Installed and launched ~/Applications/Prompt Dadi.app"
else
  echo "Built $APP"
fi
