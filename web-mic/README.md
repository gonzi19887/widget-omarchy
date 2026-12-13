# Web Mic — Omarchy Bar Widget

Use any Android or iPhone browser as a Linux PipeWire virtual microphone directly from your Omarchy bar — scan a QR code and talk.

## Features

- **Works on Android & iPhone:** Uses standard browser audio APIs (`getUserMedia` + WebSocket) in Chrome, Safari, Firefox, or Brave.
- **Zero phone apps required:** Nothing to install on your phone.
- **Zero Developer Options or USB cables:** No ADB, no USB debugging, no pairing codes.
- **QR code right in the bar popup:** Click the bar icon to start a session and display a scannable QR code immediately.
- **Local HTTPS + per-session token:** Automatically generates a self-signed TLS certificate for your LAN IP (required by mobile browsers for microphone access) and protects every session with a fresh 128-bit random token.
- **Isolated PipeWire virtual microphone (`Phone_Web_Mic`):** Creates a dedicated virtual audio source, routes browser audio exclusively into it (`node.autoconnect=false` + `pw-link`, zero speaker echo), sets it as the default input while active, and restores your previous microphone on stop.
- **AMOLED Dim Screen & Wake Lock:** Keeps the phone browser awake while streaming (`navigator.wakeLock`) and includes a pure-black `#000000` Dim Screen overlay so OLED screens consume minimal battery without suspending audio.
- **Bilingual UI:** Supports English and Spanish (`i18n/en.json`, `i18n/es.json`).

## Prerequisites

- **Node.js & npm:** Installed via `omarchy install dev-env node` (or available in `PATH` / `mise`).
- **System tools:** `openssl`, `qrencode`, and PipeWire utilities (`pactl`, `pw-cat`, `pw-link`).

Install missing packages if needed:

```bash
omarchy pkg add qrencode openssl
```

PipeWire (`pactl`, `pw-cat`, `pw-link`) and `systemd` user sessions are included by default in Omarchy.

## Install

```bash
git clone https://github.com/gonzi19887/widget-omarchy.git
cd widget-omarchy
./web-mic/install.sh
```

Optionally choose the bar section (`left`, `center`, or `right`; default is `right`):

```bash
./web-mic/install.sh --section right
```

### Firewall (UFW)

Your phone connects to the local HTTPS/WebSocket server on TCP port `47822` over your Wi-Fi network. If `ufw` is active, allow that port:

```bash
sudo ufw allow 47822/tcp comment "Omarchy Web Mic"
```

## Uninstall

```bash
./web-mic/uninstall.sh
```

To also delete the generated TLS certificate, QR image, and state in `~/.local/state/gonzidesing-web-mic`:

```bash
./web-mic/uninstall.sh --purge-data
```

---

## 3-Step Usage

1. **Click the Web Mic icon** in your Omarchy bar and start a session (the popup displays a QR code and local HTTPS URL).
2. **Scan the QR code** with your Android or iPhone camera (both devices must be on the same Wi-Fi network).
3. **Accept the local self-signed HTTPS warning once**, allow microphone permission, and tap **Start Mic** to stream audio to Linux.
4. *(Optional)* Tap **Dim Screen (AMOLED)** to turn the screen pure black while keeping Wake Lock active so your phone does not pause audio. Tap anywhere to wake the UI.

When you stop the session from the bar popup (or close the phone tab), Web Mic cleans up the virtual source and restores your previous default microphone.

---

## Architecture

```text
+-----------------------+          HTTPS + WSS (:47822, LAN)          +------------------------------+
|  Phone Browser        |  ========================================>  |  gonzidesing-web-mic daemon  |
|  (Android / iOS)      |   Self-signed TLS + 128-bit session token   |  (Node.js + ws)              |
+-----------------------+                                             +---------------+--------------+
                                                                                      |
      +-------------------------------+      HTTP (:47823, 127.0.0.1)                 | PCM via stdin
      |  Omarchy Bar Widget (QML)     |  <====================================>       v
      |  gonzidesing.web-mic          |   Status, QR PNG, Start/Stop/Mute    +--------+-------------+
      +-------------------------------+                                      |  pw-cat + pw-link    |
                                                                             +--------+-------------+
                                                                                      |
                                                                                      v
                                                                             +----------------------+
                                                                             | PipeWire Virtual Mic |
                                                                             | Phone_Web_Mic        |
                                                                             +----------------------+
```

- **Control API (`127.0.0.1:47823`):** Bound strictly to localhost; used by the Omarchy bar widget to start/stop sessions, toggle mute, rotate tokens, and fetch status.
- **Media Server (`0.0.0.0:47822`):** Starts only while a session is active; serves the mobile web page over HTTPS and receives PCM audio over WebSocket (`wss://`), authenticated by a per-session 128-bit token.
- **State directory (`~/.local/state/gonzidesing-web-mic/`):** Stores the self-signed certificate (`cert/cert.pem`, `cert/key.pem`) and the rendered QR image (`qr.png`) with `0700` permissions.

---

## Troubleshooting

### Phone cannot open the QR URL (connection timed out)
- Confirm your phone and computer are on the **same Wi-Fi network** (not cellular data or an isolated guest SSID).
- Check that your firewall allows TCP port `47822`:
  ```bash
  sudo ufw status
  sudo ufw allow 47822/tcp comment "Omarchy Web Mic"
  ```

### Browser shows a certificate warning ("Your connection is not private")
Mobile browsers require HTTPS (`secure context`) to expose `navigator.mediaDevices.getUserMedia()`. Because the server runs on a private LAN IP without a public domain, it generates a local self-signed certificate. Tap **Advanced → Proceed** (Chrome/Android) or **Show Details → Visit this website** (Safari/iOS) once per LAN IP.

### Audio pauses when locking the phone screen
Android and iOS suspend browser tabs (`AudioContext` + WebSocket) when the device is locked. Instead of pressing the physical power button, tap **Dim Screen (AMOLED)** in the Web Mic page: it keeps the Screen Wake Lock active while showing a pure-black overlay to save battery.

### Verify the PipeWire virtual microphone
While a session is active, confirm `web_mic` (`Phone_Web_Mic`) is created and selected as your default input:

```bash
pactl get-default-source
pactl list short sources
```

Apps using the system default microphone (browsers, Discord, Zoom, OBS, etc.) will automatically pick up `Phone_Web_Mic`.

### Inspect daemon service logs
```bash
systemctl --user status gonzidesing-web-mic.service
journalctl --user -u gonzidesing-web-mic.service -n 40 --no-pager
```
