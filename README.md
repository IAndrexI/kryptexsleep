# Kryptex Screen Auto-Sleep Companion

A lightweight companion bar natively docked to the Kryptex Miner application header.

## 1-Step Command (Install and Update)

To install or update the application, open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/IAndrexI/kryptexsleep/main/install.ps1 | iex
```

Running this exact same command at any time in the future will automatically stop the running instance, pull the newest files, and restart the companion with your saved settings preserved.

---

## Detailed Step-by-Step Installation

If you prefer to perform each step manually:

1. Open PowerShell on your computer.
2. Execute the install script using:
   ```powershell
   Invoke-RestMethod https://raw.githubusercontent.com/IAndrexI/kryptexsleep/main/install.ps1 | Invoke-Expression
   ```
3. The script will automatically:
   - Terminate any older background instances.
   - Create the target folder at `%LOCALAPPDATA%\KryptexAutoSleep`.
   - Download the latest `KryptexOverlay.ps1` script.
   - Configure a silent background launcher (`run-overlay.vbs`).
   - Create a shortcut in your Windows Startup directory (`shell:startup`) so it launches automatically on boot.
   - Start the companion immediately in the background.

---

## Features

- Window Integration:
  - Docks directly into the title bar of the Kryptex Miner window.
  - Automatically minimizes when Kryptex is minimized, restores when restored, and closes when Kryptex is closed.
  - Hides automatically when another application window is focused on top.
  - Positioned with clearance so the Minimize, Maximize, and Close buttons remain completely unobstructed.
  - Smooth 250 FPS native window tracking when dragging Kryptex across monitors.
- Smart Idle and Media Detection:
  - Detects real mouse cursor displacement and physical keyboard activity.
  - Video Playback Guard: Detects active YouTube, browser video, and media player playback via Windows System Media Transport Controls (SMTC) and Core Audio session peak metering to prevent the screen from sleeping while watching videos.
- Monitor Sleep and Standby:
  - Standby Mode (default on, toggleable via `POST /api/standby-mode` on the phone remote): disables DPMS sleep and uses hardware DDC/CI VCP `0xD6 = 0x02` (Standby) with a pure-black fullscreen fallback so DisplayPort monitors (such as the Sceptre Z27) enter standby instead of powering completely off.
  - Standard DPMS Mode (when Standby Mode is toggled off): uses DPMS power management to put monitors into low-power standby while GPUs continue mining at 100% capacity.
  - Non-blocking single-shot display sleep (`DefWindowProc`) and staged lock-and-sleep transitions eliminate multi-monitor flashing and UI hangs.
  - Keyboard-Only Wake: Only a physical keypress wakes the displays from sleep (mouse bumps and clicks are ignored while sleeping, and accidental wakes without a keypress automatically re-sleep).
- Hotkeys and Lock Integration:
  - Press `Win + Shift + L` or `Ctrl + Alt + L` to immediately lock and turn off screens.
  - Windows Lock integration: Pressing `Win + L` (or locking via Start Menu) automatically puts all monitors into standby mode.
- Optional Hardware Wake & USB Keyboard Fix:
  - Run `Fix-HardwareWakeAndKeyboard.bat` (as Administrator, once, then reboot) to restrict Windows S3 hardware wake to your keyboard only and disable USB Selective Suspend / hub power-off so USB keyboards do not drop out after sleep.
- Phone Remote Control (Permanent HTTPS with Biometric Passkey Verification):
  - Includes a built-in loopback HTTP server on port `8765` paired with a Node.js WebAuthn Passkey gateway (`phone-gateway/server.mjs`) on `127.0.0.1:8766` exposed over a dedicated Cloudflare Tunnel (`https://sleep.protutech.vip`).
  - Requires phone biometric verification (fingerprint or face unlock via WebAuthn Passkey, `userVerification: "required"`) before displaying status or allowing any sleep/wake control. Sessions automatically lock and clear when refreshing the page, switching tabs or apps, losing window focus, or after 5 minutes of inactivity.
  - Dedicated 1-button `Sleep Now` and `Restart PC` (`POST /api/restart`) controls with single-press disable locking: while awake, `Restart PC` is disabled; while asleep, `Sleep Now` is disabled. Each tapped button stays disabled until the opposite state is confirmed and re-enables with a retry prompt only on error or state mismatch.
  - Uses `WM_POWERBROADCAST` display-state synchronization so the phone UI accurately reports asleep/awake status even after an overlay restart.
  - To register your phone once, open `https://sleep.protutech.vip/?setup=<remoteToken>` (token is stored locally in `config.json`) and tap **Register Phone (Fingerprint / Face)**.
  - After pairing, open `https://sleep.protutech.vip` and tap **Add to Home Screen** for an app icon.
  - Auto-starts on Windows login via `run-phone-gateway.vbs`.
  - For optional LAN-only access without Cloudflare Tunnel, run `Setup-PhoneRemote.bat` once (as Administrator) and `Open-PhoneRemote.bat` for local pairing links.

---

## Repository File List

- `KryptexOverlay.ps1` - Main WPF title-bar companion, idle/media guard, Raw Input keyboard-only wake handler, and embedded loopback HTTP server (`8765`).
- `KryptexAutoSleep.ps1` - Core auto-sleep script.
- `install.ps1` - 1-step installer and updater (`%LOCALAPPDATA%\KryptexAutoSleep`).
- `run-overlay.vbs` / `run-background.vbs` / `run-phone-gateway.vbs` - Silent background launchers.
- `start.bat` / `stop.bat` / `SleepNow.bat` - Start, stop (overlay + phone gateway), and manual sleep helpers.
- `install_startup.bat` / `uninstall_startup.bat` - Manage Windows Startup shortcuts.
- `Fix-HardwareWakeAndKeyboard.ps1` / `Fix-HardwareWakeAndKeyboard.bat` - Self-elevating script enforcing keyboard-only S3 wake, disabled Fast Startup, and USB keyboard power stability.
- `phone-gateway/server.mjs` - Node.js WebAuthn Passkey biometric gateway (`127.0.0.1:8766`) powered by `@simplewebauthn/server`.
- `phone-gateway/public/app.html` - Biometric phone remote UI with dedicated 1-button `Sleep Now` and `Wake Display`.
- `phone-gateway/package.json` / `phone-gateway/package-lock.json` - Gateway Node.js dependencies.
- `start-phone-gateway.ps1` - Starts the biometric gateway and dedicated Cloudflare Tunnel.
- `phone-ui.html` - Optional LAN/Tailscale phone remote UI served directly from port `8765`.
- `Setup-PhoneRemote.ps1` / `Setup-PhoneRemote.bat` / `Open-PhoneRemote.bat` - Optional local firewall setup and pairing link helpers.
- `assets/branding/` - Application logo assets (`logo.svg`, `logo.png`, `logo.ico`).
- `CHANGELOG.md` - Detailed history of updates and fixes.

---

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for the full release and fix history.
