#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SECTION="right"

usage() {
  cat <<'EOF'
Usage: ./install.sh [--section <left|center|right>]

Options:
  --section <pos>   Bar section for the Phone Mic widget (default: right)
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

# Check required system tools
missing_tools=()
needs_android_pkgs=false

for tool in scrcpy adb pactl pw-link systemd-run; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    missing_tools+=("$tool")
    if [[ "$tool" == "scrcpy" || "$tool" == "adb" ]]; then
      needs_android_pkgs=true
    fi
  fi
done

if [[ ${#missing_tools[@]} -gt 0 ]]; then
  echo "Error: Missing required tool(s): ${missing_tools[*]}" >&2
  if [[ "$needs_android_pkgs" == true ]]; then
    echo "Install Android/scrcpy dependencies with:" >&2
    echo "  omarchy pkg add scrcpy android-tools" >&2
  fi
  echo "Ensure PipeWire (pactl, pw-link) and systemd user sessions (systemd-run) are available." >&2
  exit 1
fi

BIN_DIR="$HOME/.local/bin"
BIN_PATH="$BIN_DIR/phone-mic"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/gonzidesing.phone-mic"

echo "Installing phone-mic CLI to $BIN_PATH..."
mkdir -p "$BIN_DIR"
cp "$SCRIPT_DIR/bin/phone-mic" "$BIN_PATH"
chmod +x "$BIN_PATH"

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

echo "Validating Omarchy plugin..."
omarchy plugin validate "$PLUGIN_DIR"

echo "Adding widget to Omarchy bar (section: $SECTION)..."
omarchy bar put gonzidesing.phone-mic --section "$SECTION"
omarchy-shell shell reloadPlugins || true

echo ""
echo "Phone Mic widget installed successfully!"
echo "Left-click the microphone icon in your bar to toggle, or right-click to open controls."
