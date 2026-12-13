#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SECTION="right"

usage() {
  cat <<'EOF'
Usage: ./install.sh [--section <left|center|right>]

Options:
  --section <pos>   Bar section for the WhatsApp widget (default: right)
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

# Check required and optional system tools
if ! command -v qrencode >/dev/null 2>&1; then
  echo "Error: Required tool 'qrencode' is not installed." >&2
  echo "Install it with: omarchy pkg add qrencode" >&2
  exit 1
fi

missing_optional_tools=()
missing_optional_pkgs=()

add_pkg_once() {
  local pkg="$1"
  local existing
  for existing in "${missing_optional_pkgs[@]:-}"; do
    [[ "$existing" == "$pkg" ]] && return 0
  done
  missing_optional_pkgs+=("$pkg")
}

if ! command -v wl-paste >/dev/null 2>&1; then
  missing_optional_tools+=("wl-paste")
  add_pkg_once "wl-clipboard"
fi
if ! command -v wl-copy >/dev/null 2>&1; then
  missing_optional_tools+=("wl-copy")
  add_pkg_once "wl-clipboard"
fi
if ! command -v mpv >/dev/null 2>&1; then
  missing_optional_tools+=("mpv")
  add_pkg_once "mpv"
fi
if ! command -v zenity >/dev/null 2>&1; then
  missing_optional_tools+=("zenity")
  add_pkg_once "zenity"
fi
if ! command -v xdg-open >/dev/null 2>&1; then
  missing_optional_tools+=("xdg-open")
  add_pkg_once "xdg-utils"
fi

if [[ ${#missing_optional_tools[@]} -gt 0 ]]; then
  echo "Warning: Optional tools not found: ${missing_optional_tools[*]}" >&2
  echo "For full clipboard, image picker, viewer, and audio support, install them with:" >&2
  echo "  omarchy pkg add ${missing_optional_pkgs[*]}" >&2
fi

DAEMON_DIR="$HOME/.local/share/gonzidesing-whatsapp"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/gonzidesing.whatsapp"
SYSTEMD_DIR="$HOME/.config/systemd/user"
SERVICE_FILE="$SYSTEMD_DIR/gonzidesing-whatsapp.service"

echo "Installing WhatsApp local daemon to $DAEMON_DIR..."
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
  "$SCRIPT_DIR/plugin/Panel.qml" \
  "$SCRIPT_DIR/plugin/PlainText.qml" \
  "$SCRIPT_DIR/plugin/Api.js" \
  "$PLUGIN_DIR/"
cp "$SCRIPT_DIR/plugin/i18n/en.json" "$SCRIPT_DIR/plugin/i18n/es.json" "$PLUGIN_DIR/i18n/"

echo "Writing systemd user service to $SERVICE_FILE..."
mkdir -p "$SYSTEMD_DIR"
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Local WhatsApp Web daemon for Omarchy desktop widget
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$NODE_BIN %h/.local/share/gonzidesing-whatsapp/index.js
Environment=PATH=/usr/share/omarchy/bin:/usr/local/bin:/usr/bin:/bin
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF

echo "Enabling and starting gonzidesing-whatsapp.service..."
systemctl --user daemon-reload
systemctl --user enable --now gonzidesing-whatsapp.service

echo "Validating Omarchy plugin..."
omarchy plugin validate "$PLUGIN_DIR"

echo "Adding widget to Omarchy bar (section: $SECTION)..."
omarchy bar put gonzidesing.whatsapp --section "$SECTION"
omarchy-shell shell reloadPlugins || true

echo ""
echo "WhatsApp widget installed successfully!"
echo "Click the WhatsApp icon in your bar and scan the QR code to link your device."
