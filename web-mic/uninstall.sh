#!/usr/bin/env bash
set -euo pipefail

PURGE_DATA=false

usage() {
  cat <<'EOF'
Usage: ./uninstall.sh [--purge-data]

Options:
  --purge-data   Also delete local TLS certificate, QR image, and state in ~/.local/state/gonzidesing-web-mic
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

SERVICE_NAME="gonzidesing-web-mic.service"
SERVICE_FILE="$HOME/.config/systemd/user/$SERVICE_NAME"
DAEMON_DIR="$HOME/.local/share/gonzidesing-web-mic"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/gonzidesing.web-mic"
STATE_DIR="$HOME/.local/state/gonzidesing-web-mic"

echo "Stopping and disabling $SERVICE_NAME..."
systemctl --user disable --now "$SERVICE_NAME" 2>/dev/null || true
rm -f "$SERVICE_FILE"
systemctl --user daemon-reload

echo "Removing daemon and plugin files..."
rm -rf "$DAEMON_DIR" "$PLUGIN_DIR"

if [[ "$PURGE_DATA" == true ]]; then
  echo "Purging local state data at $STATE_DIR..."
  rm -rf "$STATE_DIR"
else
  echo "Kept local state data at $STATE_DIR (use --purge-data to remove it)."
fi

echo "Reloading Omarchy shell plugins..."
omarchy-shell shell reloadPlugins || true

echo "Web Mic widget uninstalled."
