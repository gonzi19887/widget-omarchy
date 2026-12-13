#!/usr/bin/env bash
set -euo pipefail

PURGE_DATA=false

usage() {
  cat <<'EOF'
Usage: ./uninstall.sh [--purge-data]

Options:
  --purge-data   Also delete saved Wi-Fi address and state in ~/.local/state/phone-mic
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge-data)
      PURGE_DATA=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

BIN_PATH="$HOME/.local/bin/phone-mic"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/gonzidesing.phone-mic"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/phone-mic"

echo "Stopping active phone-mic session (if running)..."
if [[ -x "$BIN_PATH" ]]; then
  "$BIN_PATH" stop >/dev/null 2>&1 || true
else
  systemctl --user stop phone-mic-scrcpy.service 2>/dev/null || true
  systemctl --user reset-failed phone-mic-scrcpy.service 2>/dev/null || true
fi

echo "Removing CLI and plugin files..."
rm -f "$BIN_PATH"
rm -rf "$PLUGIN_DIR"

if [[ "$PURGE_DATA" == true ]]; then
  echo "Purging local state data at $STATE_DIR..."
  rm -rf "$STATE_DIR"
else
  echo "Kept local state data at $STATE_DIR (use --purge-data to remove it)."
fi

echo "Reloading Omarchy shell plugins..."
omarchy-shell shell reloadPlugins || true

echo "Phone Mic widget uninstalled."
