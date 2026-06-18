#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

SCRIPT_SOURCE="$PWD/CodexTrafficBridge.py"
SCRIPT_ROOTS=(
  "$HOME/Library/Application Support/iTerm2/Scripts"
  "$HOME/.config/iterm2/AppSupport/Scripts"
)

for SCRIPT_ROOT in "${SCRIPT_ROOTS[@]}"; do
  AUTOLAUNCH_DIR="$SCRIPT_ROOT/AutoLaunch"
  MENU_SCRIPT_TARGET="$SCRIPT_ROOT/CodexTrafficBridge.py"
  AUTOLAUNCH_SCRIPT_TARGET="$AUTOLAUNCH_DIR/CodexTrafficBridge.py"

  mkdir -p "$AUTOLAUNCH_DIR"
  cp "$SCRIPT_SOURCE" "$MENU_SCRIPT_TARGET"
  cp "$SCRIPT_SOURCE" "$AUTOLAUNCH_SCRIPT_TARGET"
  chmod +x "$MENU_SCRIPT_TARGET" "$AUTOLAUNCH_SCRIPT_TARGET"
done

echo "Installed iTerm bridge script:"
for SCRIPT_ROOT in "${SCRIPT_ROOTS[@]}"; do
  echo "$SCRIPT_ROOT/CodexTrafficBridge.py"
  echo "$SCRIPT_ROOT/AutoLaunch/CodexTrafficBridge.py"
done
echo
echo "Next steps:"
echo "1. Run it from iTerm menu: Scripts -> CodexTrafficBridge"
echo "2. Restart iTerm to let AutoLaunch start it automatically"
echo "3. Verify status file:"
echo "   cat '$HOME/Library/Application Support/CodexTrafficLight/status.json'"
echo
if [ ! -d "$HOME/Library/Application Support/iTerm2/iterm2env" ]; then
  echo "Note: iTerm Python runtime was not found at:"
  echo "$HOME/Library/Application Support/iTerm2/iterm2env"
  echo "If the status file is not created, open iTerm: Scripts -> Manage -> Console,"
  echo "then run Scripts -> Manage -> Check for updated runtime."
fi
