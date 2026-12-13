# widget-omarchy

A collection of custom bar widgets and companion services for the [Omarchy](https://omarchy.org) Linux desktop shell.

## Widgets

| Widget | Description | Directory |
| --- | --- | --- |
| **WhatsApp** | Bar unread counter and interactive chat panel backed by a local WhatsApp Web daemon | [`whatsapp/`](whatsapp/) |
| **Phone Mic** | Use an Android phone as a PipeWire virtual microphone over USB or Wi-Fi via `scrcpy` | [`phone-mic/`](phone-mic/) |
| **Web Mic** | Use any Android or iPhone browser as a PipeWire virtual microphone via QR code (no apps or USB debugging) | [`web-mic/`](web-mic/) |

## Quick Install

Clone the repository and run the installer for the widget you want:

```bash
git clone https://github.com/gonzi19887/widget-omarchy.git
cd widget-omarchy

# Install WhatsApp widget
./whatsapp/install.sh

# Install Phone Mic widget
./phone-mic/install.sh

# Install Web Mic widget
./web-mic/install.sh
```

See each widget's `README.md` for prerequisites, options, and uninstallation instructions.

## License

MIT — see [`LICENSE`](LICENSE).
