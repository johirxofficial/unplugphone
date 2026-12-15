# UnplugPhone

**Use your Android phone from your laptop — over Wi-Fi or USB.**

![license](https://img.shields.io/badge/license-MIT-blue.svg)
![platform](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-lightgrey.svg)
![scrcpy](https://img.shields.io/badge/scrcpy-3.0%2B-green.svg)
![dependencies](https://img.shields.io/badge/no%20account-no%20root-no%20ads-brightgreen.svg)

UnplugPhone is a tiny, zero-config launcher for [scrcpy](https://github.com/Genymobile/scrcpy).
It finds your phone, remembers it, and opens the mirror. There is no account, no cloud,
no background service, no root — just one phone and one laptop on the same network.

```text
   phone (screen off)  ──────────Wi-Fi──────►  laptop (full control)
        locked away                              Facebook, Messenger,
        in your pocket                            YouTube, WhatsApp, ...
```

---

## Features

- **Wireless first.** Finds the phone with mDNS, then falls back to the last known
  address, then to the classic `:5555` port, then to USB.
- **Pair once.** Wireless debugging pairing is handled in the terminal — 6-digit code,
  that's it. The endpoint is cached, so the next run is instant.
- **USB when you want it.** `--usb` / `-Usb` forces a cable; `--wireless` / `-Wireless`
  flips a USB phone onto Wi-Fi and you can unplug the cable.
- **Screen-off mode.** The phone display goes black while the laptop keeps full control.
  Android's own 5-minute timeout is suspended for the session, so the phone does not
  lock itself in the middle of your work.
- **No config files.** One script per platform, no dependencies beyond scrcpy + adb.
- **Readable output.** Every step prints what it found and what it is about to do.

## Requirements

| | |
|---|---|
| Phone | Android 5.0+ (Android 11+ for wireless debugging pairing) |
| Laptop | Windows 10/11, macOS 12+, or a modern Linux desktop |
| Software | [scrcpy](https://github.com/Genymobile/scrcpy) 3.0+ (bundles `adb`) |
| Network | Phone and laptop on the same Wi-Fi, for the wireless mode |

## Install

### Windows

```powershell
winget install Genymobile.scrcpy
git clone https://github.com/johirxofficial/unplugphone.git
cd unplugphone
.\unplugphone.bat
```

Or double-click **`unplugphone.bat`**. To get desktop icons, run once:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

### macOS

```bash
brew install scrcpy
git clone https://github.com/johirxofficial/unplugphone.git
cd unplugphone
chmod +x unplugphone.sh
./unplugphone.sh
```

### Linux

```bash
sudo apt install scrcpy        # Debian / Ubuntu / Mint
# or: sudo pacman -S scrcpy    # Arch
git clone https://github.com/johirxofficial/unplugphone.git
cd unplugphone
chmod +x unplugphone.sh
./unplugphone.sh
```

## Phone setup (once)

1. **Settings → About phone** → tap **Build number** 7 times.
2. **Settings → Developer options** → turn on **USB debugging**.
3. For Wi-Fi, also turn on **Wireless debugging** (Android 11+).
4. Plug in a data cable and tap **Allow** on the phone when it asks.

That is the whole setup. No app to install on the phone.

## Usage

```bash
# Windows (PowerShell)
.\unplugphone.ps1                 # Wi-Fi if possible, otherwise USB
.\unplugphone.ps1 -ScreenOff      # phone display off, laptop keeps working
.\unplugphone.ps1 -Wireless       # move a USB phone to Wi-Fi, then start
.\unplugphone.ps1 -Usb            # cable only
.\unplugphone.ps1 -Serial 192.168.1.110:5555
.\unplugphone.ps1 -DryRun         # print the command, launch nothing

# macOS / Linux
./unplugphone.sh
./unplugphone.sh --screen-off
./unplugphone.sh --wireless
./unplugphone.sh --usb --dry-run
```

| Windows | macOS / Linux | What it does |
|---|---|---|
| `-Usb` | `--usb` | Use a USB-connected phone only |
| `-Wireless` | `--wireless` | Switch a USB phone to Wi-Fi via `adb tcpip 5555` |
| `-ScreenOff` | `--screen-off` | Phone display off, session stays awake and unlocked |
| `-Serial <id>` | `--serial <id>` | Pick one device (`R58NA4JSGNH` or `1.2.3.4:5555`) |
| `-Options "<args>"` | `--options "<args>"` | Extra scrcpy flags (default `--max-size=1600 --max-fps=60`) |
| `-DryRun` | `--dry-run` | Show the resolved phone and scrcpy command |
| `-Version` / `-Help` | `--version` / `--help` | Version / help |

### Screen-off mode

This is the mode for "phone in my pocket, work on the laptop".

| State | Phone screen | Laptop |
|---|---|---|
| Normal mirror | on | shows the same screen |
| **`-ScreenOff`** | **black** | **full control, apps usable** |
| Power button / real lock | black + locked | **lock screen only** |

`-ScreenOff` passes two scrcpy flags and fixes one Android setting itself:

- `--turn-screen-off` — the display is off, but the device stays awake and unlocked.
- `--power-off-on-close` — the display stays off after you close the window.
- **screen timeout** — the launcher reads Android's `screen_off_timeout` and raises it
  to 24 h for the session (the usual value is 5 min), then restores the old value when
  scrcpy exits. Doing this outside scrcpy means it also works if you unlock the phone
  after the session has already started — otherwise Android would lock the phone again
  five minutes later.

If the terminal is force-killed (not closed normally), the 24 h timeout can stay
behind. Reset it with:

```bash
adb shell settings put system screen_off_timeout 300000
```

**If the phone is locked when you start**, the lock screen is what scrcpy can show —
Android does not let ADB see past a secure lock. Unlock it in the window with your
PIN/pattern, then press **`Alt+O`** (scrcpy's "screen off" shortcut; use `Super+O` if your
Alt is grabbed by the desktop). The phone display goes black but the phone stays
unlocked, and the laptop keeps working.

> No tool can mirror a genuinely locked phone. That is an Android security boundary,
> not a bug in this launcher.

### First time without a cable (Android 11+)

Wireless debugging can pair over Wi-Fi — no USB cable at all:

1. On the phone: **Developer options → Wireless debugging** → **Pair device with pairing code**.
2. Leave that dialog open. It shows a 6-digit code and an **IP:port inside the dialog**.
3. Run the launcher. It finds the phone in pairing mode and asks for the code.
   Type the code from the dialog.
4. The launcher then connects on its own and opens the mirror.

The catch: Android uses **two different ports**. The one inside the pairing dialog is
for pairing only, and it dies when the dialog closes. The port at the top of the
**Wireless debugging** screen is for connecting afterwards. Mixing them up gives
`protocol fault (couldn't read status message)` — this is the most common pairing
failure.

If the launcher cannot pair automatically (mDNS blocked by the router or a VPN), it
asks for the pairing IP:port from the dialog — type that, then the code again. You can
always do it by hand:

```bash
adb pair 192.168.1.110:37123      # IP:port from the pairing dialog
adb connect 192.168.1.110:37545   # IP:port at the top of Wireless debugging
```

Pairing is remembered. After a reboot you only re-enable Wireless debugging (the toggle
is off after boot) — no new code is needed.

## How it connects

1. A phone already connected over Wi-Fi → use it.
2. mDNS discovery (`adb mdns services`) → connect, or pair with the 6-digit code.
3. Last endpoint that worked (cached in `%LOCALAPPDATA%\UnplugPhone` or
   `~/.cache/unplugphone`) → connect.
4. USB fallback → use that.
5. Still nothing → restart the adb server and rescan once, then ask for `IP:port`.

After a reboot the phone forgets the wireless link. Just run the launcher again:
mDNS finds the new port, or the cached IP is retried on `:5555`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `adb: no devices/emulators found` | Replug the cable, tap **Allow** on the phone, run `adb devices` |
| `unauthorized` | Unlock the phone and accept the USB debugging prompt |
| Phone not found over Wi-Fi | Same network (not guest), phone unlocked, **Wireless debugging** on |
| Works on USB, not Wi-Fi | Router client isolation / AP isolation is on — use USB or a hotspot |
| `scrcpy: command not found` | Install scrcpy (see above); `adb` comes with it |
| `protocol fault (couldn't read status message)` when pairing | You used the connect port, or the dialog closed. Use the IP:port **inside** the pairing dialog and keep it open |
| `failed to connect` after pairing | The connect port changed — open Wireless debugging and use the IP:port at the top |
| Pairing prompt never appears | VPN on the phone or laptop, guest Wi-Fi, or mDNS blocked; pair manually with `adb pair` |
| `adb connect` fails after you delete the PC on the phone | That is "Forget": open **Pair device with pairing code**, keep it open, run the launcher and press Enter to rescan |
| Mirror is laggy | Lower quality: `-Options "--max-size=1024 --max-fps=30"` |
| Black window, no picture | Update scrcpy; try `--video-codec=h264` in `-Options` |
| Lock screen instead of apps | Phone is locked — unlock it, then press `Alt+O` |

## FAQ

**Does this need root?** No. It uses standard ADB debugging, the same as any scrcpy setup.

**Is anything sent to a server?** No. Traffic is your phone ↔ your laptop on the LAN.

**Can I use it for social media?** Yes — you are driving the phone yourself, manually.
Automating actions may violate an app's terms of service; this tool does not automate
anything, it only mirrors the screen and forwards input.

**Does it survive a reboot?** Install once, run again after any reboot. Enabling USB
debugging stays on; the wireless port changes and is rediscovered automatically.

**Is the phone still charging?** On USB yes, slowly. On Wi-Fi it runs on battery.

## বাংলা Quick Start

```text
১. ফোনে: Settings → About phone → Build number ৭ বার ট্যাপ
২. Settings → Developer options → USB debugging চালু
   (ওয়াইফাইয়ের জন্য Wireless debugging-ও চালু)
৩. ল্যাপটপে: winget install Genymobile.scrcpy
৪. unplugphone.bat ডাবল-ক্লিক
```

ফোনের স্ক্রিন বন্ধ রেখে ল্যাপটপে কাজ করতে `unplugphone.bat -ScreenOff`।
ফোন লক থাকলে ল্যাপটপের উইন্ডোতে পিন দিয়ে আনলক করুন, তারপর **Alt+O** চাপুন —
ফোনের ডিসপ্লে বন্ধ হবে, ফোন আনলকই থাকবে।

## Credits

Built on [scrcpy](https://github.com/Genymobile/scrcpy) by Genymobile and the Android
Open Source Project's `adb`. UnplugPhone is just the missing 100 lines of glue.

## License

[MIT](LICENSE)
