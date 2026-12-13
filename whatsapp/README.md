# WhatsApp Widget for Omarchy

An Omarchy bar widget and interactive chat panel backed by a local Node.js WhatsApp Web daemon (`@whiskeysockets/baileys`).

## Features

- **Bar status & unread badge** — Displays connection state (`connected`, `qr`, `connecting`, `disconnected`, `offline`) and live unread message count directly in the Omarchy bar.
- **Interactive chat panel** — Browse recent chats, read conversations, and send text messages without leaving your workspace.
- **Images** — View incoming images, copy them to the clipboard, open them in your default viewer, or send images from disk or directly from the Wayland clipboard with optional captions.
- **Voice messages** — Play and stop incoming voice notes directly from the panel using `mpv`.
- **In-panel QR linking** — Link a device by scanning the QR code rendered directly inside the panel, and disconnect at any time.
- **Theme & i18n aware** — Follows the active Omarchy theme and language (`en` and `es` included).
- **Local-only daemon** — Runs as a `systemd --user` service bound strictly to `127.0.0.1:47821`.

## Prerequisites

- **Omarchy Linux** with the Omarchy shell (`omarchy` and `omarchy-shell` CLI tools).
- **Node.js & npm** — Install with:
  ```bash
  omarchy install dev-env node
  ```
- **Required system package:**
  - `qrencode` — Generates the QR code image for device linking.
- **Optional system packages** (recommended for full media & clipboard support):
  - `wl-clipboard` (`wl-paste`, `wl-copy`) — Paste and copy images via Wayland clipboard.
  - `mpv` — Voice message playback.
  - `zenity` — Native file picker for attaching images.
  - `xdg-utils` (`xdg-open`) — Open images in your default desktop viewer.

Install any missing system packages on Omarchy with:

```bash
omarchy pkg add qrencode wl-clipboard mpv zenity xdg-utils
```

## Installation

Run the installer script from this repository:

```bash
./whatsapp/install.sh
```

By default, the widget is added to the `right` section of the bar. You can choose `left`, `center`, or `right`:

```bash
./whatsapp/install.sh --section right
```

The installer performs the following steps:

1. Verifies `node`, `npm`, and `qrencode` (and warns if optional media tools are missing).
2. Copies the local daemon to `~/.local/share/gonzidesing-whatsapp/` and installs production npm dependencies.
3. Copies the Omarchy QML plugin to `~/.config/omarchy/plugins/gonzidesing.whatsapp/`.
4. Generates and enables `~/.config/systemd/user/gonzidesing-whatsapp.service` using your detected `node` binary.
5. Validates the plugin, places it on the bar, and reloads Omarchy shell plugins.

## Linking WhatsApp (QR Code)

1. Click the **WhatsApp** icon in the Omarchy bar to open the panel.
2. Wait a few seconds for the QR code to appear.
3. On your phone, open **WhatsApp → Linked Devices → Link a Device** and scan the QR code.
4. Once linked, your recent chats and unread counter will sync automatically.

## Uninstallation

Remove the service, daemon, and plugin (keeps local session data in `~/.local/state/gonzidesing-whatsapp` in case you reinstall):

```bash
./whatsapp/uninstall.sh
```

To also delete all local session credentials, cached chat metadata, and downloaded media:

```bash
./whatsapp/uninstall.sh --purge-data
```

## Troubleshooting

- **Widget shows "WhatsApp daemon offline":**
  Check the user service status and logs:
  ```bash
  systemctl --user status gonzidesing-whatsapp.service
  journalctl --user -u gonzidesing-whatsapp.service -n 50 --no-pager
  ```
- **QR code does not appear:**
  Make sure `qrencode` is installed (`command -v qrencode`), then restart the daemon:
  ```bash
  systemctl --user restart gonzidesing-whatsapp.service
  ```
- **Widget does not appear on the bar:**
  Validate the plugin and reload plugins manually:
  ```bash
  omarchy plugin validate ~/.config/omarchy/plugins/gonzidesing.whatsapp
  omarchy bar put gonzidesing.whatsapp --section right
  omarchy-shell shell reloadPlugins
  ```
- **Clipboard image paste or voice playback fails:**
  Confirm `wl-clipboard`, `mpv`, `zenity`, and `xdg-utils` are installed.

## Privacy & Terms of Service Notice

- **Local-only storage:** All session credentials, chat metadata, and cached media remain strictly on your machine under `~/.local/state/gonzidesing-whatsapp/`. The daemon listens only on `127.0.0.1:47821` and does not send telemetry or connect to any third-party backend other than WhatsApp's own servers.
- **Unofficial client:** This project uses [`@whiskeysockets/baileys`](https://github.com/WhiskeySockets/Baileys), an unofficial open-source implementation of the WhatsApp Web protocol. It is not affiliated with, endorsed by, or supported by WhatsApp or Meta. Use at your own risk and in accordance with WhatsApp's Terms of Service.
