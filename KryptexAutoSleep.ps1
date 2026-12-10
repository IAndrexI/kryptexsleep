# KryptexAutoSleep.ps1
# Pure Background Worker for Mining Screen Sleep
# - Only turns screen off (display standby, no lock, no PC sleep)
# - Zero flickering on wake-up: single-shot display-off trigger + wake grace period
# - Listens for [Win + Shift + L] and [Ctrl + Alt + L] hotkeys
# - Logs diagnostics to activity.log

$idleThresholdMinutes = 20
$idleThresholdSeconds = $idleThresholdMinutes * 60

$logPath = "E:\AI\KryptexAutoSleep\activity.log"

function Write-Log ($msg) {
    $time = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $entry = "[$time] $msg"
    Add-Content -Path $logPath -Value $entry -ErrorAction SilentlyContinue
    try {
        if ((Get-Item $logPath -ErrorAction SilentlyContinue).Length -gt 500KB) {
            $lines = Get-Content $logPath -Tail 500
            Set-Content -Path $logPath -Value $lines
        }
    } catch {}
}

Write-Log "Kryptex Auto-Sleep Background Service Starting..."

$minerProcesses = @(
    'kryptex_*',
    'Kryptex',
    'xmrig*',
    'nbminer*',
    'gminer*',
    'lolminer*',
    't-rex*',
    'rigel*',
    'srbminer*',
    'teamredminer*'
)

Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

public class Win32WorkerClean {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] public struct MSG {
        public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public POINT pt;
    }

    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern bool PeekMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax, uint wRemoveMsg);

    public const uint WM_HOTKEY = 0x0312;
    public const uint PM_REMOVE = 0x0001;

    public const uint MOD_ALT = 0x0001;
    public const uint MOD_CONTROL = 0x0002;
    public const uint MOD_SHIFT = 0x0004;
    public const uint MOD_WIN = 0x0008;

    private static int lastX = -1, lastY = -1;
    private static long lastActivityTick = 0;

    public static void ResetActivity() {
        lastActivityTick = Environment.TickCount;
        POINT pt;
        if (GetCursorPos(out pt)) {
            lastX = pt.x;
            lastY = pt.y;
        }
    }

    public static bool CheckForUserInput() {
        bool inputDetected = false;
        long now = Environment.TickCount;
        if (lastActivityTick == 0) lastActivityTick = now;

        POINT pt;
        if (GetCursorPos(out pt)) {
            if (lastX != -1) {
                int dx = Math.Abs(pt.x - lastX);
                int dy = Math.Abs(pt.y - lastY);
                if (dx > 2 || dy > 2) {
                    inputDetected = true;
                }
            }
            lastX = pt.x;
            lastY = pt.y;
        }

        if ((GetAsyncKeyState(1) & 0x8000) != 0 || 
            (GetAsyncKeyState(2) & 0x8000) != 0 || 
            (GetAsyncKeyState(4) & 0x8000) != 0) {
            inputDetected = true;
        }

        if (!inputDetected) {
            for (int k = 8; k <= 222; k++) {
                if ((GetAsyncKeyState(k) & 0x8000) != 0) {
                    inputDetected = true;
                    break;
                }
            }
        }

        if (inputDetected) {
            lastActivityTick = now;
            return true;
        }
        return false;
    }

    public static int GetIdleSeconds() {
        CheckForUserInput();
        long now = Environment.TickCount;
        long diff = now - lastActivityTick;
        if (diff < 0) { lastActivityTick = now; return 0; }
        return (int)(diff / 1000);
    }

    public static void TurnScreenOff() {
        PostMessage((IntPtr)0xFFFF, 0x0112, (IntPtr)0xF170, (IntPtr)2);
    }

    public static void RegisterKeys() {
        RegisterHotKey(IntPtr.Zero, 1, MOD_WIN | MOD_SHIFT, 0x4C); // Win+Shift+L
        RegisterHotKey(IntPtr.Zero, 2, MOD_CONTROL | MOD_ALT, 0x4C); // Ctrl+Alt+L
    }

    public static void UnregisterKeys() {
        UnregisterHotKey(IntPtr.Zero, 1);
        UnregisterHotKey(IntPtr.Zero, 2);
    }
}
'@

[Win32WorkerClean]::RegisterKeys()
Write-Log "Hotkeys registered successfully (Win+Shift+L, Ctrl+Alt+L)."

$msg = New-Object Win32WorkerClean+MSG
$isScreenOff = $false
$wakeGraceUntilTick = 0
$lastCheckTick = [Environment]::TickCount

try {
    while ($true) {
        # 1. Hotkey Processing
        while ([Win32WorkerClean]::PeekMessage([ref]$msg, [IntPtr]::Zero, 0, 0, [Win32WorkerClean]::PM_REMOVE)) {
            if ($msg.message -eq [Win32WorkerClean]::WM_HOTKEY) {
                Write-Log "Hotkey triggered. Turning screen off."
                Start-Sleep -Milliseconds 300
                [Win32WorkerClean]::TurnScreenOff()
                $isScreenOff = $true
                $wakeGraceUntilTick = [Environment]::TickCount + 8000
                [Win32WorkerClean]::ResetActivity()
            }
        }

        # 2. Check for User Wake-Up Input
        $now = [Environment]::TickCount
        $userInput = [Win32WorkerClean]::CheckForUserInput()

        if ($userInput) {
            if ($isScreenOff) {
                Write-Log "User input detected (mouse or key). Waking up cleanly."
                $isScreenOff = $false
                $wakeGraceUntilTick = $now + 15000
            }
        }

        # 3. Check Idle Timer (Every 2 seconds)
        if (-not $isScreenOff -and ($now -gt $wakeGraceUntilTick)) {
            if (($now - $lastCheckTick) -ge 2000 -or ($now - $lastCheckTick) -lt 0) {
                $lastCheckTick = $now

                $activeMiners = Get-Process -Name $minerProcesses -ErrorAction SilentlyContinue
                if ($activeMiners) {
                    $idleSec = [Win32WorkerClean]::GetIdleSeconds()
                    if ($idleSec -ge $idleThresholdSeconds) {
                        Write-Log "Idle threshold reached ($idleSec s) while mining. Turning screen off once."
                        [Win32WorkerClean]::TurnScreenOff()
                        $isScreenOff = $true
                    }
                }
            }
        }

        Start-Sleep -Milliseconds 150
    }
} finally {
    [Win32WorkerClean]::UnregisterKeys()
    Write-Log "Kryptex Auto-Sleep Background Service Stopped."
}
