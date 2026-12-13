# Phone Mic — Omarchy Bar Widget

Use any Android phone as a low-latency Linux microphone directly from your Omarchy bar, powered by `scrcpy` and native PipeWire virtual audio routing.

## Features

- **Zero Android apps required:** Uses built-in Android ADB + `scrcpy` audio streaming — nothing to install on your phone.
- **Native PipeWire virtual microphone (`Android_Mic`):** Automatically creates a virtual audio source, routes `scrcpy` exclusively to it (zero speaker echo/loopback), sets it as the default input, and restores your previous microphone on stop.
- **USB or Wi-Fi:** Works over USB cable or wirelessly on your local network.
- **1-click bar toggle:** Left-click the bar icon to start/stop; right-click for status, refresh, and 1-click USB-to-Wi-Fi setup.
- **Bilingual UI:** Supports English and Spanish (`i18n/en.json`, `i18n/es.json`).

## Prerequisites

Install `scrcpy` and `android-tools` (for `adb`):

```bash
omarchy pkg add scrcpy android-tools
```

PipeWire (`pactl`, `pw-link`) and `systemd` user sessions (`systemd-run`) are included by default in Omarchy.

## Install

```bash
git clone https://github.com/gonzi19887/widget-omarchy.git
cd widget-omarchy
./phone-mic/install.sh
```

Optionally choose the bar section (`left`, `center`, or `right`; default is `right`):

```bash
./phone-mic/install.sh --section right
```

## Uninstall

```bash
./phone-mic/uninstall.sh
```

To also delete saved Wi-Fi connection state in `~/.local/state/phone-mic`:

```bash
./phone-mic/uninstall.sh --purge-data
```

---

## One-Time Phone Setup

### Why Developer Options are required

Android does not allow external computers to capture raw microphone audio over ADB without explicit user authorization. Enabling **Developer Options** and debugging is an Android OS security requirement for `scrcpy`. You only need to do this **once**.

### Step 1: Enable Developer Options on Android

1. Open **Settings → About phone** (on some devices: **Settings → About phone → Software information**).
2. Tap **Build number** **7 times** until Android confirms *"You are now a developer!"* (enter your PIN if prompted).

### Step 2: Connect your phone (choose Option A or Option B)

#### Option A: USB → Wi-Fi in 1 click (recommended)

Works on all Android versions supported by `scrcpy` audio (Android 11+):

1. Open **Settings → System → Developer options** and enable **USB debugging**.
2. Plug your phone into your computer with a USB cable.
3. On your phone screen, tap **Allow** on the *"Allow USB debugging?"* prompt (check **Always allow from this computer**).
4. **Right-click** the Phone Mic icon in your Omarchy bar and click **Setup Wi-Fi (USB)** (or run `phone-mic wifi` in a terminal).
5. Unplug the USB cable.
6. **Left-click** the Phone Mic icon in the bar whenever you want to talk.

> You can also keep using USB directly without running Wi-Fi setup — `phone-mic` automatically prefers an active USB connection when plugged in.

#### Option B: 100% cable-free setup (Android 11+)

No USB cable needed at all:

1. Ensure your phone and computer are on the **same Wi-Fi network**.
2. Open **Settings → System → Developer options → Wireless debugging** and toggle it **On**.
3. Note the **IP address & Port** shown on the main Wireless Debugging screen (this is your `<connect_ip:port>`, e.g. `192.168.1.50:37421`).
4. Tap **Pair device with pairing code** to view the pairing `<pair_ip:port>` and 6-digit `<code>`.
5. Run in your terminal:

```bash
phone-mic pair <pair_ip:port> <6-digit-code> <connect_ip:port>
```

Example:

```bash
phone-mic pair 192.168.1.50:41235 482910 192.168.1.50:37421
```

Once paired and connected, your phone's address is saved automatically and you can **left-click** the bar icon to toggle the microphone.

---

## Daily Usage

- **Left-click bar icon:** Toggle the Android microphone on/off.
- **Right-click bar icon:** Open the popup card showing active device or saved Wi-Fi address, Start/Stop, Refresh, and Setup Wi-Fi (USB).

### CLI Reference

```bash
phone-mic start [serial]                                    # Start virtual mic (auto-detects USB or saved Wi-Fi)
phone-mic stop                                              # Stop stream and restore previous default mic
phone-mic wifi                                              # Enable TCP/IP ADB over USB and save Wi-Fi address
phone-mic pair <pair_ip:port> <6-digit-code> [connect_ip:port]  # Pair via Android 11+ Wireless Debugging
phone-mic status                                            # Show running state, device, and PipeWire source
```

## Troubleshooting

### `unauthorized` device in `adb devices`
Unlock your phone and accept the **"Allow USB debugging?"** dialog. Check *"Always allow from this computer"* so you are not prompted again.

### Verify the PipeWire virtual microphone
While active, confirm `phone_mic` (`Android_Mic`) is set as your default input:

```bash
pactl get-default-source
pactl list short sources
```

Apps using the system default microphone (browsers, Discord, Zoom, OBS, etc.) will automatically pick up `Android_Mic`.

### Wi-Fi connection stops working after rebooting the phone
- **Option A (`phone-mic wifi`):** Android resets `adb tcpip 5555` after a phone reboot. Plug in USB briefly and click **Setup Wi-Fi (USB)** again.
- **Option B (Wireless Debugging):** Android may assign a new connection port when Wireless Debugging is toggled. Check the new `IP address & Port` on the Wireless Debugging screen and reconnect:
  ```bash
  adb connect <new_ip:port>
  printf '%s\n' '<new_ip:port>' > "${XDG_STATE_HOME:-$HOME/.local/state}/phone-mic/wifi_addr"
  ```

### Inspect `scrcpy` service logs
```bash
journalctl --user -u phone-mic-scrcpy.service -n 30 --no-pager
```
