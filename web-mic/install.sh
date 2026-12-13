#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SECTION="right"

usage() {
  cat <<'EOF'
Usage: ./install.sh [--section <left|center|right>]

Options:
  --section <pos>   Bar section for the Web Mic widget (default: right)
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --section)
      if [[ $# -lt 2 ]]; then
        echo "Error: --section requires a value (left, center, or right)." >&2
        exit 1
      fi
      SECTION="$2"
      shift 2
      ;;
    --section=*)
      SECTION="${1#*=}"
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

case "$SECTION" in
  left|center|right) ;;
  *)
    echo "Error: Invalid section '$SECTION'. Expected one of: left, center, right." >&2
    exit 1
    ;;
esac

# Detect Node.js and npm
NODE_BIN=""
if command -v node >/dev/null 2>&1; then
  NODE_BIN="$(command -v node)"
elif command -v mise >/dev/null 2>&1 && mise which node >/dev/null 2>&1; then
  NODE_BIN="$(mise which node)"
fi

if [[ -z "$NODE_BIN" || ! -x "$NODE_BIN" ]]; then
  echo "Error: Node.js was not found in PATH or mise." >&2
  echo "Install it with: omarchy install dev-env node" >&2
  exit 1
fi

NODE_DIR="$(dirname "$NODE_BIN")"
NPM_BIN=""
if command -v npm >/dev/null 2>&1; then
  NPM_BIN="$(command -v npm)"
elif [[ -x "$NODE_DIR/npm" ]]; then
  NPM_BIN="$NODE_DIR/npm"
elif command -v mise >/dev/null 2>&1 && mise which npm >/dev/null 2>&1; then
  NPM_BIN="$(mise which npm)"
fi

if [[ -z "$NPM_BIN" || ! -x "$NPM_BIN" ]]; then
  echo "Error: npm was not found in PATH or alongside Node.js." >&2
  echo "Install Node.js and npm with: omarchy install dev-env node" >&2
  exit 1
fi

# Check required system tools
missing_tools=()
for tool in openssl qrencode pactl pw-cat pw-link; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    missing_tools+=("$tool")
  fi
done

if [[ ${#missing_tools[@]} -gt 0 ]]; then
  echo "Error: Missing required tool(s): ${missing_tools[*]}" >&2
  echo "Install missing packages (for example: omarchy pkg add qrencode openssl) and ensure PipeWire (pactl, pw-cat, pw-link) is available." >&2
  exit 1
fi

DAEMON_DIR="$HOME/.local/share/gonzidesing-web-mic"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/gonzidesing.web-mic"
SYSTEMD_DIR="$HOME/.config/systemd/user"
SERVICE_FILE="$SYSTEMD_DIR/gonzidesing-web-mic.service"

echo "Installing Web Mic daemon to $DAEMON_DIR..."
mkdir -p "$DAEMON_DIR"
cp "$SCRIPT_DIR/daemon/package.json" "$SCRIPT_DIR/daemon/index.js" "$DAEMON_DIR/"

(
  cd "$DAEMON_DIR"
  PATH="$NODE_DIR:$PATH" "$NPM_BIN" install --omit=dev
)

echo "Installing Omarchy plugin to $PLUGIN_DIR..."
mkdir -p "$PLUGIN_DIR/i18n"
cp \
  "$SCRIPT_DIR/plugin/manifest.json" \
  "$SCRIPT_DIR/plugin/BarWidget.qml" \
  "$PLUGIN_DIR/"
cp \
  "$SCRIPT_DIR/plugin/i18n/en.json" \
  "$SCRIPT_DIR/plugin/i18n/es.json" \
  "$PLUGIN_DIR/i18n/"

echo "Writing systemd user service to $SERVICE_FILE..."
mkdir -p "$SYSTEMD_DIR"
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Omarchy Web Mic (Browser-to-PipeWire Virtual Microphone Daemon)
After=pipewire.service pipewire-pulse.service wireplumber.service

[Service]
Type=simple
ExecStart=$NODE_BIN %h/.local/share/gonzidesing-web-mic/index.js
Environment=PATH=/usr/share/omarchy/bin:/usr/local/bin:/usr/bin:/bin
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF

echo "Enabling and starting gonzidesing-web-mic.service..."
systemctl --user daemon-reload
systemctl --user enable --now gonzidesing-web-mic.service

echo "Validating Omarchy plugin..."
omarchy plugin validate "$PLUGIN_DIR"

echo "Adding widget to Omarchy bar (section: $SECTION)..."
omarchy bar put gonzidesing.web-mic --section "$SECTION"
omarchy-shell shell reloadPlugins || true

echo ""
echo "Web Mic widget installed successfully!"
echo "Click the Web Mic icon in your bar to start a session and scan the QR code from your phone."
echo ""
echo "Firewall note: If ufw is active, allow TCP port 47822 on your LAN so your phone can connect:"
echo "  sudo ufw allow 47822/tcp comment \"Omarchy Web Mic\""
