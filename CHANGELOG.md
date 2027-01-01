# Changelog

All notable changes to Kryptex Screen Auto-Sleep Companion are documented in this file.

## 2026-12-28

### Biometric Phone Remote and Dedicated 1-Button Sleep/Wake
- Added toggleable **Standby Mode (DDC/CI)** (`standbyMode`, persisted in `config.json`, default `true`, `POST /api/standby-mode`) which disables DPMS sleep and puts monitors into hardware DDC/CI Standby (`VCP 0xD6 = 0x02`) with a pure-black fullscreen fallback for any monitor where DDC/CI fails, preventing DisplayPort monitors (like the Sceptre Z27) from powering completely off.
- Replaced the phone remote `Wake Display` button with `Restart PC` (`POST /api/restart`) so tapping it while asleep triggers a clean Windows restart (`shutdown.exe /r /t 3`) with single-press disable locking.
- Added dedicated `Sleep Now` (`POST /api/sleep`) and `Restart PC` (`POST /api/restart`) controls in both `phone-gateway/public/app.html` and `phone-ui.html`.
- Enforced single-press disable locking: the tapped action stays disabled until the opposite state is verified, preventing duplicate requests and accidental double-taps; failed or mismatched calls re-enable the button with a retry prompt.
- Improved `WakeScreen` in `KryptexOverlay.ps1` using `SendInput` paired with `DefWindowProc(SC_MONITORPOWER, -1)`, a background 1.5-second `PowerSetRequest(PowerRequestDisplayRequired)` hold, and `SetThreadExecutionState` pulse.
- Added `WM_POWERBROADCAST` display-state synchronization (`displayState: 0`) so phone status accurately reflects sleeping monitors even after restarting the overlay.
- Added idempotent handling for `/api/sleep` and `/api/wake` routes on the embedded loopback HTTP server (`127.0.0.1:8765`).
- Added permanent HTTPS biometric gateway (`phone-gateway/server.mjs` on `127.0.0.1:8766`) using `@simplewebauthn/server` over a dedicated Cloudflare Tunnel.
- Enforced platform passkey verification (`userVerification: "required"`) with one-time 2-minute challenges, rate limiting, CSP nonces, and a 5-minute sliding session TTL (`__Host-kryptex_bio` cookie).
- Added automatic login reset on page refresh, tab/app switch (`visibilitychange`), focus loss (`blur`), page hide/close (`pagehide`), and bfcache restore (`pageshow`), clearing the session both server-side (on `GET /` and `POST /auth/logout`) and client-side with a short biometric-prompt guard to prevent false locks during unlock.
- Added background startup launcher scripts (`start-phone-gateway.ps1`, `run-phone-gateway.vbs`) and updated `stop.bat` to stop the gateway cleanly.

### Embedded Phone Remote HTTP Server and PWA
- Added a zero-dependency `TcpListener` HTTP server inside `KryptexOverlay.ps1` on port `8765` with an auto-generated `remoteToken` saved in local `config.json`.
- Created `phone-ui.html` for optional LAN/Tailscale access with token-to-cookie redirect, strict CSP nonces, and route/origin checks.
- Added `Setup-PhoneRemote.ps1`, `Setup-PhoneRemote.bat`, and `Open-PhoneRemote.bat` for local firewall configuration and pairing URL retrieval.

### Keyboard-Only Wake, Smooth Sleep, and USB Stability
- Replaced blocking broadcast monitor-power calls with single-shot `DefWindowProc(ourHwnd, 0x0112, 0xF170, 2)` and deduplicated `LockWorkStation` + `SessionLock` transitions to eliminate multi-monitor flashing and UI hangs.
- Moved `powercfg` calls to background execution and skipped redundant power-plan switches when already on High or Ultimate Performance.
- Added passive Raw Input (`WM_INPUT` + `RIDEV_INPUTSINK`) and `GUID_CONSOLE_DISPLAY_STATE` tracking so only a physical keypress wakes displays from sleep; mouse bumps and clicks are ignored and non-keyboard wakes automatically re-sleep.
- Added self-elevating `Fix-HardwareWakeAndKeyboard.ps1` and `Fix-HardwareWakeAndKeyboard.bat` to enforce keyboard-only S3 hardware wake, disable `RTCWAKE`, disable Fast Startup (`HiberbootEnabled=0`), and turn off USB Selective Suspend / hub power-off for keyboard stability.

### Max-Performance Sleep Power Plan
- Automatically switches to High or Ultimate Performance when entering sleep mode while leaving network adapters active, then restores the previous power plan on wake.

## Earlier Releases

### Multi-DPI Support, Media Guard, and 1-Step Installer
- Added 1-step install and update script (`install.ps1`) targeting `%LOCALAPPDATA%\KryptexAutoSleep` with Startup shortcut creation and preserved `config.json` settings.
- Added native C# 250 FPS window tracking docked cleanly to the Kryptex Miner header with unobstructed window controls and automatic hide when another window is focused.
- Added active video/media playback guard using Windows System Media Transport Controls (SMTC) and Core Audio (WASAPI) peak metering.
- Added `Win + Shift + L`, `Ctrl + Alt + L`, and Windows Lock (`Win + L`) sleep integration.
