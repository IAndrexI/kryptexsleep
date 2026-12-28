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
- Monitor Sleep and Wake:
  - Uses DPMS power management to put monitors into low-power standby while GPUs continue mining at 100% capacity.
  - Non-blocking single-shot display sleep (`DefWindowProc`) and staged lock-and-sleep transitions eliminate multi-monitor flashing and UI hangs.
  - Keyboard-Only Wake: Only a physical keypress wakes the displays from sleep (mouse bumps and clicks are ignored while sleeping, and accidental wakes without a keypress automatically re-sleep).
- Hotkeys and Lock Integration:
  - Press `Win + Shift + L` or `Ctrl + Alt + L` to immediately lock and turn off screens.
  - Windows Lock integration: Pressing `Win + L` (or locking via Start Menu) automatically puts all monitors into standby mode.
- Optional Hardware Wake & USB Keyboard Fix:
  - Run `Fix-HardwareWakeAndKeyboard.bat` (as Administrator, once, then reboot) to restrict Windows S3 hardware wake to your keyboard only and disable USB Selective Suspend / hub power-off so USB keyboards do not drop out after sleep.
- Phone Remote Control (LAN Wi-Fi and Tailscale):
  - Includes a built-in, zero-dependency HTTP server on port `8765` protected by an auto-generated access token stored locally in `config.json`.
  - Run `Setup-PhoneRemote.bat` once (as Administrator) to add a Windows Firewall rule restricted strictly to your local subnet and Tailscale (`100.64.0.0/10`).
  - Run `Open-PhoneRemote.bat` on your PC to view and copy your private phone pairing URLs (`http://127.0.0.1:8765/pair`, accessible only from the PC itself).
  - Open the URL on your phone browser and choose **Add to Home Screen** to install the web app icon.
  - For a 1-tap home-screen toggle widget (Android HTTP Shortcuts, Samsung Modes & Routines, or iOS Shortcuts), send a `POST` request to `/api/toggle-sleep`, `/api/sleep`, `/api/wake`, or `/api/toggle-autosleep` with header `X-Auth-Token` (or `?token=...`).
