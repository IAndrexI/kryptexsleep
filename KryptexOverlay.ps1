# KryptexOverlay.ps1
# Bound Kryptex Screen Auto-Sleep Companion
# - Native 250 FPS C# window tracking thread (moves instantaneously as fast as Kryptex is dragged)
# - Positioned 235px left of right border so Minimize, Maximize, and Close buttons remain 100% visible
# - Automatically hides when a different window is on top, when Kryptex is minimized, or when Kryptex is closed
# - Auto-switches to interactive WinSta0\Default desktop if launched from an isolated session
# - DPMS Display standby (monitors sleep, GPUs continue mining at 100% capacity)
# - Real-idle detection: filtered mouse cursor displacement (> 8px) & passive keyboard Raw Input
# - Keyboard-only wake from sleep (mouse bumps/clicks do not wake display; auto re-sleeps if woken without keypress)
# - Global hotkeys: [Win + Shift + L] and [Ctrl + Alt + L]
# - Windows Lock detection: automatically sleeps screens on Win+L (SessionSwitch)

$script:baseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $script:baseDir) { $script:baseDir = "E:\AI\KryptexAutoSleep" }
$script:logPath = Join-Path $script:baseDir "activity.log"
$script:configPath = Join-Path $script:baseDir "config.json"

function Write-Log ($msg) {
    $time = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $entry = "[$time] $msg"
    Add-Content -Path $script:logPath -Value $entry -ErrorAction SilentlyContinue
    try {
        if ((Get-Item $script:logPath -ErrorAction SilentlyContinue).Length -gt 500KB) {
            $lines = Get-Content $script:logPath -Tail 500
            Set-Content -Path $script:logPath -Value $lines
        }
    } catch {}
}

try {
    if (-not ([System.Management.Automation.PSTypeName]'Win32KryptexBoundV7').Type) {
        Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class Win32KryptexBoundV7 {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CreateProcessW(
        string lpApplicationName, string lpCommandLine, IntPtr lpProcessAttributes, IntPtr lpThreadAttributes,
        bool bInheritHandles, uint dwCreationFlags, IntPtr lpEnvironment, string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("user32.dll")] public static extern IntPtr GetThreadDesktop(int dwThreadId);
    [DllImport("kernel32.dll")] public static extern int GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool GetUserObjectInformation(IntPtr hObj, int nIndex, StringBuilder pvInfo, int nLength, out int lpnLengthNeeded);

    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
    [DllImport("user32.dll")] public static extern IntPtr DefWindowProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool LockWorkStation();
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hWnd);

    [StructLayout(LayoutKind.Sequential)]
    public struct RAWINPUTDEVICE {
        public ushort usUsagePage;
        public ushort usUsage;
        public uint dwFlags;
        public IntPtr hwndTarget;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RAWINPUTHEADER {
        public uint dwType;
        public uint dwSize;
        public IntPtr hDevice;
        public IntPtr wParam;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RAWKEYBOARD {
        public ushort MakeCode;
        public ushort Flags;
        public ushort Reserved;
        public ushort VKey;
        public uint Message;
        public uint ExtraInformation;
    }

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] pRawInputDevices, uint uiNumDevices, uint cbSize);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint GetRawInputData(IntPtr hRawInput, uint uiCommand, IntPtr pData, ref uint pcbSize, uint cbSizeHeader);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr RegisterPowerSettingNotification(IntPtr hRecipient, ref Guid PowerSettingGuid, uint Flags);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UnregisterPowerSettingNotification(IntPtr Handle);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc enumProc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumDesktopWindows(IntPtr hDesktop, EnumWindowsProc enumProc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr OpenDesktop(string lpszDesktop, uint dwFlags, bool fInherit, uint dwDesiredAccess);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr hDesktop);

    public static string GetCurrentDesktopName() {
        IntPtr hdesk = GetThreadDesktop(GetCurrentThreadId());
        StringBuilder dname = new StringBuilder(256);
        int needed;
        GetUserObjectInformation(hdesk, 2, dname, 256, out needed);
        return dname.ToString();
    }

    public static int RelaunchOnDefaultDesktop(string scriptPath, string workDir) {
        STARTUPINFO si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(si);
        si.lpDesktop = "Winsta0\\Default";
        si.dwFlags = 1;
        si.wShowWindow = 0;

        string cmdLine = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File \"" + scriptPath + "\"";
        PROCESS_INFORMATION pi;
        bool ok = CreateProcessW(null, cmdLine, IntPtr.Zero, IntPtr.Zero, false, 0x08000000, IntPtr.Zero, workDir, ref si, out pi);
        if (!ok) return -Marshal.GetLastWin32Error();
        return pi.dwProcessId;
    }

    public static long NowMs() {
        return (Stopwatch.GetTimestamp() * 1000L) / Stopwatch.Frequency;
    }

    private static int lastX = -1, lastY = -1;
    private static long lastActivityMs = 0;
    public static volatile bool ForceSleepMode = false;
    private static bool[] heldAtSleep = new bool[256];
    private static long keyIgnoreUntilMs = 0;
    public static long LastKeyPressMs = 0;
    public static long LastTurnOffMs = 0;
    public static volatile int CurrentDisplayState = 1; // 0=Off, 1=On, 2=Dimmed
    public static readonly Guid GUID_CONSOLE_DISPLAY_STATE = new Guid("6FE69556-704A-47A0-8F24-C28D936FDA47");

    public static IntPtr RegisterInputAndPowerNotifications(IntPtr hwnd) {
        try {
            RAWINPUTDEVICE[] rid = new RAWINPUTDEVICE[1];
            rid[0].usUsagePage = 0x01; // Generic Desktop
            rid[0].usUsage = 0x06;     // Keyboard
            rid[0].dwFlags = 0x00000100; // RIDEV_INPUTSINK (passive background WM_INPUT)
            rid[0].hwndTarget = hwnd;
            RegisterRawInputDevices(rid, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)));
        } catch {}

        try {
            Guid g = GUID_CONSOLE_DISPLAY_STATE;
            return RegisterPowerSettingNotification(hwnd, ref g, 0);
        } catch {
            return IntPtr.Zero;
        }
    }

    public static void ResetActivity() {
        lastActivityMs = NowMs();
        POINT pt;
        if (GetCursorPos(out pt)) {
            lastX = pt.x;
            lastY = pt.y;
        }
    }

    public static void BeginSleepInputGuard(int keyBounceMs) {
        keyIgnoreUntilMs = NowMs() + keyBounceMs;
        for (int k = 8; k < 255; k++) {
            heldAtSleep[k] = (GetAsyncKeyState(k) & 0x8000) != 0;
        }
        POINT pt;
        if (GetCursorPos(out pt)) {
            lastX = pt.x;
            lastY = pt.y;
        }
    }

    public static bool ProcessRawKeyboardInput(IntPtr lParam, out int vkey) {
        vkey = 0;
        if (lParam == IntPtr.Zero) return false;
        uint headerSize = (uint)Marshal.SizeOf(typeof(RAWINPUTHEADER));
        uint size = 0;
        GetRawInputData(lParam, 0x10000003, IntPtr.Zero, ref size, headerSize);
        if (size == 0 || size > 256) return false;

        IntPtr buf = Marshal.AllocHGlobal((int)size);
        try {
            if (GetRawInputData(lParam, 0x10000003, buf, ref size, headerSize) != size) return false;
            RAWINPUTHEADER hdr = (RAWINPUTHEADER)Marshal.PtrToStructure(buf, typeof(RAWINPUTHEADER));
            if (hdr.dwType != 1) return false; // RIM_TYPEKEYBOARD

            RAWKEYBOARD kb = (RAWKEYBOARD)Marshal.PtrToStructure(IntPtr.Add(buf, (int)headerSize), typeof(RAWKEYBOARD));
            vkey = kb.VKey;
            if (vkey == 0 || vkey == 0xFF) return false;

            bool isKeyUp = (kb.Flags & 0x0001) != 0;
            if (isKeyUp) {
                if (vkey < 256) heldAtSleep[vkey] = false;
                return false;
            }

            long now = NowMs();
            lastActivityMs = now;
            if (vkey < 256 && heldAtSleep[vkey]) return false;
            if (now < keyIgnoreUntilMs) return false;

            LastKeyPressMs = now;
            return true;
        } finally {
            Marshal.FreeHGlobal(buf);
        }
    }

    public static bool ProcessPowerBroadcast(IntPtr wParam, IntPtr lParam, out int displayState) {
        displayState = CurrentDisplayState;
        if ((int)wParam != 0x8013 || lParam == IntPtr.Zero) return false; // PBT_POWERSETTINGCHANGE
        Guid g = (Guid)Marshal.PtrToStructure(lParam, typeof(Guid));
        if (g != GUID_CONSOLE_DISPLAY_STATE) return false;
        int dataLen = Marshal.ReadInt32(lParam, 16);
        if (dataLen < 4) return false;
        displayState = Marshal.ReadInt32(lParam, 20);
        CurrentDisplayState = displayState;
        return true;
    }

    // Fallback keyboard-only wake poll used while ScreenSleeping == true (never wakes on mouse)
    public static bool CheckKeyboardWake(out string triggerReason) {
        triggerReason = "";
        long now = NowMs();
        for (int k = 8; k <= 254; k++) {
            bool down = (GetAsyncKeyState(k) & 0x8000) != 0;
            if (heldAtSleep[k]) {
                if (!down) heldAtSleep[k] = false;
                continue;
            }
            if (down && now >= keyIgnoreUntilMs) {
                lastActivityMs = now;
                LastKeyPressMs = now;
                triggerReason = string.Format("Key VK_{0}", k);
                return true;
            }
        }
        return false;
    }

    // Normal awake idle tracking: both mouse and keyboard reset the idle timer
    public static void PollAwakeActivity() {
        long now = NowMs();
        if (lastActivityMs == 0) lastActivityMs = now;

        POINT pt;
        if (GetCursorPos(out pt)) {
            if (lastX != -1) {
                int dx = Math.Abs(pt.x - lastX);
                int dy = Math.Abs(pt.y - lastY);
                if (dx > 8 || dy > 8) {
                    lastActivityMs = now;
                }
            }
            lastX = pt.x;
            lastY = pt.y;
        }

        if ((GetAsyncKeyState(1) & 0x8000) != 0 ||
            (GetAsyncKeyState(2) & 0x8000) != 0 ||
            (GetAsyncKeyState(4) & 0x8000) != 0) {
            lastActivityMs = now;
            return;
        }

        for (int k = 8; k <= 254; k++) {
            if ((GetAsyncKeyState(k) & 0x8000) != 0) {
                lastActivityMs = now;
                return;
            }
        }
    }

    public static int GetIdleSeconds() {
        PollAwakeActivity();
        long now = NowMs();
        long diff = now - lastActivityMs;
        if (diff < 0) { lastActivityMs = now; return 0; }
        return (int)(diff / 1000);
    }

    public static volatile bool ScreenSleeping = false;

    public static void TurnScreenOff(IntPtr ourHwnd) {
        LastTurnOffMs = NowMs();
        ScreenSleeping = true;
        BeginSleepInputGuard(450);

        // Single-shot DefWindowProc on our own window handle (avoids HWND_BROADCAST hangs & flashing)
        if (ourHwnd != IntPtr.Zero) {
            DefWindowProc(ourHwnd, 0x0112, (IntPtr)0xF170, (IntPtr)2);
        } else {
            PostMessage((IntPtr)0xFFFF, 0x0112, (IntPtr)0xF170, (IntPtr)2);
        }
    }

    public static void RunHiddenPowerCfg(string args) {
        ThreadPool.QueueUserWorkItem(_ => {
            try {
                ProcessStartInfo psi = new ProcessStartInfo("powercfg.exe", args);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                using (Process p = Process.Start(psi)) {
                    if (p != null) p.WaitForExit(3000);
                }
            } catch {}
        });
    }

    private static readonly Guid CLSID_MMDeviceEnumerator = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
    private static readonly Guid IID_IAudioSessionManager2 = new Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F");

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator {
        int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IntPtr ppDevices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioSessionManager2 {
        [PreserveSig] int NotImpl1();
        [PreserveSig] int NotImpl2();
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessionEnum);
    }

    [Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioSessionEnumerator {
        [PreserveSig] int GetCount(out int sessionCount);
        [PreserveSig] int GetSession(int sessionIndex, out IAudioSessionControl session);
    }

    [Guid("F4B1A599-7266-4319-A8CA-E70ACB11E8CD"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioSessionControl {
        [PreserveSig] int GetState(out int pRetVal);
    }

    [Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioSessionControl2 {
        [PreserveSig] int GetState(out int pRetVal);
        [PreserveSig] int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string value, [MarshalAs(UnmanagedType.LPStruct)] Guid eventContext);
        [PreserveSig] int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string value, [MarshalAs(UnmanagedType.LPStruct)] Guid eventContext);
        [PreserveSig] int GetGroupingParam(out Guid pRetVal);
        [PreserveSig] int SetGroupingParam([MarshalAs(UnmanagedType.LPStruct)] Guid overrideVal, [MarshalAs(UnmanagedType.LPStruct)] Guid eventContext);
        [PreserveSig] int RegisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int UnregisterAudioSessionNotification(IntPtr client);

        [PreserveSig] int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        [PreserveSig] int GetProcessId(out uint pRetVal);
        [PreserveSig] int IsSystemSoundsSession();
        [PreserveSig] int SetDuckingPreference(bool optOut);
    }

    [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioMeterInformation {
        [PreserveSig] int GetPeakValue(out float pfPeak);
    }

    public static bool IsBrowserAudioAudible(out string activeApp) {
        activeApp = "";
        try {
            Type t = Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator, true);
            var enumerator = (IMMDeviceEnumerator)Activator.CreateInstance(t);
            IMMDevice dev;
            if (enumerator.GetDefaultAudioEndpoint(0, 1, out dev) != 0 || dev == null) return false;

            Guid iid = IID_IAudioSessionManager2;
            object o;
            if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) != 0 || o == null) {
                Marshal.ReleaseComObject(dev);
                return false;
            }

            var mgr = (IAudioSessionManager2)o;
            IAudioSessionEnumerator se;
            if (mgr.GetSessionEnumerator(out se) != 0 || se == null) {
                Marshal.ReleaseComObject(mgr);
                Marshal.ReleaseComObject(dev);
                return false;
            }

            int count;
            se.GetCount(out count);
            bool isPlaying = false;

            for (int i = 0; i < count; i++) {
                IAudioSessionControl ctl;
                if (se.GetSession(i, out ctl) == 0 && ctl != null) {
                    int state = 0;
                    ctl.GetState(out state);
                    // 1 = AudioSessionStateActive
                    if (state == 1) {
                        uint pid = 0;
                        var ctl2 = ctl as IAudioSessionControl2;
                        if (ctl2 != null) ctl2.GetProcessId(out pid);

                        float peak = 0.0f;
                        var meter = ctl as IAudioMeterInformation;
                        if (meter != null) meter.GetPeakValue(out peak);

                        if (pid > 0) {
                            try {
                                var p = Process.GetProcessById((int)pid);
                                string pName = p.ProcessName.ToLower();
                                if (pName.Contains("chrome") || pName.Contains("vivaldi") || pName.Contains("msedge") || 
                                    pName.Contains("firefox") || pName.Contains("brave") || pName.Contains("opera") ||
                                    pName.Contains("spotify") || pName.Contains("vlc") || pName.Contains("mpc-hc") ||
                                    pName.Contains("wmplayer")) {
                                    if (peak > 0.0005f) {
                                        activeApp = string.Format("{0} (Peak: {1:P1})", p.ProcessName, peak);
                                        isPlaying = true;
                                    }
                                }
                            } catch {}
                        }
                    }
                    Marshal.ReleaseComObject(ctl);
                    if (isPlaying) break;
                }
            }

            Marshal.ReleaseComObject(se);
            Marshal.ReleaseComObject(mgr);
            Marshal.ReleaseComObject(dev);
            return isPlaying;
        } catch (Exception ex) {
            activeApp = "Error: " + ex.Message;
            return false;
        }
    }

    public static IntPtr FindKryptex() {
        IntPtr visibleMatch = IntPtr.Zero;
        IntPtr anyMatch = IntPtr.Zero;

        EnumWindowsProc proc = (hWnd, lParam) => {
            if (!IsWindow(hWnd)) return true;
            StringBuilder cls = new StringBuilder(64);
            GetClassName(hWnd, cls, 64);
            if (cls.ToString() == "Chrome_WidgetWin_1") {
                StringBuilder title = new StringBuilder(128);
                GetWindowText(hWnd, title, 128);
                string t = title.ToString();
                if (t == "Kryptex") {
                    if (IsWindowVisible(hWnd) && !IsIconic(hWnd)) {
                        visibleMatch = hWnd;
                        return false;
                    }
                    if (anyMatch == IntPtr.Zero) {
                        anyMatch = hWnd;
                    }
                }
            }
            return true;
        };

        EnumWindows(proc, IntPtr.Zero);
        if (visibleMatch != IntPtr.Zero) return visibleMatch;

        IntPtr hDesk = OpenDesktop("Default", 0, false, 0x01FF);
        if (hDesk != IntPtr.Zero) {
            EnumDesktopWindows(hDesk, proc, IntPtr.Zero);
            CloseDesktop(hDesk);
        }

        return (visibleMatch != IntPtr.Zero) ? visibleMatch : anyMatch;
    }

    private static Thread trackerThread;
    private static volatile bool trackerRunning = false;
    private static long wakeStabilizeUntilMs = 0;

    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);

    public static void NotifyDisplayResuming() {
        ScreenSleeping = false;
        // Hold all window repositioning/DWM work for 3s while the GPUs re-train every display link
        wakeStabilizeUntilMs = NowMs() + 3000;
        // Only poke display power if Windows hasn't already woken the display on keypress
        if (CurrentDisplayState != 1) {
            SetThreadExecutionState(0x00000003);
        }
    }

    public static void StartNativeTracker(IntPtr ourHwnd) {
        if (trackerRunning) return;
        trackerRunning = true;
        trackerThread = new Thread(() => {
            IntPtr cachedKryp = IntPtr.Zero;
            int lastSearchTick = 0;
            int lastPosX = -99999, lastPosY = -99999;
            bool wasShown = false;

            while (trackerRunning) {
                try {
                    // Pause window tracking & DWM updates while monitors are sleeping, or during display wake stabilization
                    // so SetWindowPos/DWM does not interfere with the GPU driver restoring display link training across multi-monitors
                    if (ScreenSleeping) {
                        Thread.Sleep(250);
                        continue;
                    }

                    long nowMs = NowMs();
                    if (nowMs < wakeStabilizeUntilMs) {
                        // Keep the overlay hidden while displays wake; it reappears smoothly afterwards
                        if (wasShown || IsWindowVisible(ourHwnd)) {
                            ShowWindow(ourHwnd, 0);
                            wasShown = false;
                        }
                        Thread.Sleep(100);
                        continue;
                    }

                    int now = Environment.TickCount;

                    if (cachedKryp == IntPtr.Zero || !IsWindow(cachedKryp) || (now - lastSearchTick) > 500) {
                        cachedKryp = FindKryptex();
                        lastSearchTick = now;
                    }

                    bool shouldShow = false;
                    int targetX = 0, targetY = 0;

                    if (cachedKryp != IntPtr.Zero && IsWindowVisible(cachedKryp) && !IsIconic(cachedKryp)) {
                        IntPtr fg = GetForegroundWindow();
                        // Only show when Kryptex or our companion bar is the active foreground window
                        if (fg == cachedKryp || fg == ourHwnd) {
                            RECT r;
                            if (GetWindowRect(cachedKryp, out r)) {
                                int kw = r.Right - r.Left;
                                int kh = r.Bottom - r.Top;
                                if (kw > 200 && kh > 100) {
                                    RECT ourR;
                                    GetWindowRect(ourHwnd, out ourR);
                                    int ourW = ourR.Right - ourR.Left;
                                    if (ourW <= 50) ourW = 425;

                                    int clearance = 235; // Default profile for 150% DPI (e.g. ANDREX workstation)
                                    string host = Environment.MachineName;
                                    if (!string.Equals(host, "ANDREX", StringComparison.OrdinalIgnoreCase)) {
                                        // Dynamic DPI adaptation for friends' PCs
                                        uint dpi = GetDpiForWindow(cachedKryp);
                                        if (dpi == 0) dpi = GetDpiForWindow(ourHwnd);
                                        if (dpi == 0) dpi = 96;
                                        double scale = dpi / 96.0;
                                        // Standard Windows caption buttons (Minimize, Maximize, Close) take ~140px at 100% DPI + margin
                                        clearance = (int)(155 * scale);
                                    }

                                    targetX = r.Right - ourW - clearance;
                                    targetY = (r.Top >= -2000) ? (r.Top + 6) : 6;
                                    shouldShow = true;
                                }
                            }
                        }
                    }

                    if (shouldShow) {
                        if (!wasShown || targetX != lastPosX || targetY != lastPosY) {
                            // HWND_TOPMOST = -1, SWP_NOSIZE (0x0001) | SWP_NOACTIVATE (0x0010) | SWP_SHOWWINDOW (0x0040) | SWP_ASYNCWINDOWPOS (0x4000) = 0x4051
                            SetWindowPos(ourHwnd, (IntPtr)(-1), targetX, targetY, 0, 0, 0x4051);
                            lastPosX = targetX;
                            lastPosY = targetY;
                            wasShown = true;
                        }
                    } else {
                        if (wasShown || IsWindowVisible(ourHwnd)) {
                            ShowWindow(ourHwnd, 0); // SW_HIDE
                            wasShown = false;
                        }
                    }
                } catch {}
                Thread.Sleep(4); // ~250 FPS native tracking
            }
        });
        trackerThread.IsBackground = true;
        trackerThread.Start();
    }

    public static void StopNativeTracker() {
        trackerRunning = false;
    }
}
'@
    }

    $curDesk = [Win32KryptexBoundV7]::GetCurrentDesktopName()
    if ($curDesk -and ($curDesk -ne "Default")) {
        $newPid = [Win32KryptexBoundV7]::RelaunchOnDefaultDesktop($MyInvocation.MyCommand.Path, $script:baseDir)
        Write-Log "Relaunched from isolated desktop '$curDesk' onto Winsta0\Default (PID: $newPid)."
        if ($newPid -gt 0) {
            try {
                $childProc = [System.Diagnostics.Process]::GetProcessById($newPid)
                $childProc.WaitForExit()
            } catch {}
        }
        exit 0
    }

    Write-Log "Kryptex Companion Option Service Starting on desktop '$curDesk'..."

    [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime] | Out-Null
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    $script:asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { 
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' 
    })[0]

    function Invoke-WinRTAwait($WinRtTask, $ResultType) {
        if (-not $script:asTaskGeneric -or -not $WinRtTask) { return $null }
        $asTask = $script:asTaskGeneric.MakeGenericMethod($ResultType)
        $netTask = $asTask.Invoke($null, @($WinRtTask))
        $netTask.Wait(400) | Out-Null
        return $netTask.Result
    }

    function Test-IsVideoOrAudioPlaying {
        # 1. Check Windows System Media Transport Controls (YouTube / browser media sessions)
        try {
            $sessionManagerAsync = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()
            $sessionManager = Invoke-WinRTAwait $sessionManagerAsync ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
            if ($sessionManager) {
                $sessions = $sessionManager.GetSessions()
                foreach ($s in $sessions) {
                    $pb = $s.GetPlaybackInfo()
                    # PlaybackStatus 4 = Playing
                    if ($pb -and $pb.PlaybackStatus -eq 4) {
                        return @{ IsPlaying = $true; Source = "Video/Media: $($s.SourceAppUserModelId)" }
                    }
                }
            }
        } catch {}

        # 2. Check Core Audio WASAPI Peak metering for browsers (Vivaldi, Chrome, Edge, Firefox, Brave, etc.)
        try {
            $activeApp = ""
            if ([Win32KryptexBoundV7]::IsBrowserAudioAudible([ref]$activeApp)) {
                return @{ IsPlaying = $true; Source = "Browser Audio: $activeApp" }
            }
        } catch {}

        return @{ IsPlaying = $false; Source = "" }
    }

    function Parse-TimeString ($text) {
        if (-not $text) { return $null }
        $clean = $text.Trim().ToLower()
        if ($clean -match '^(\d+)\s*(s|sec|secs|second|seconds)$') {
            $val = [int]$matches[1]
            if ($val -gt 0) { return @{ Seconds = $val; Formatted = "$val sec" } }
        }
        elseif ($clean -match '^(\d+)\s*(m|min|mins|minute|minutes)$') {
            $val = [int]$matches[1]
            if ($val -gt 0) { return @{ Seconds = ($val * 60); Formatted = "$val min" } }
        }
        elseif ($clean -match '^(\d+)$') {
            $val = [int]$matches[1]
            if ($val -gt 0) { return @{ Seconds = ($val * 60); Formatted = "$val min" } }
        }
        return $null
    }

    $script:autoSleepEnabled = $true
    $script:timeInputText = "20 min"
    $script:idleThresholdSeconds = 1200

    if (Test-Path $script:configPath) {
        try {
            $cfg = Get-Content $script:configPath -Raw | ConvertFrom-Json
            if ($cfg.timeText) { $script:timeInputText = $cfg.timeText }
            if ($cfg.seconds) { $script:idleThresholdSeconds = [int]$cfg.seconds }
            if ($cfg.PSObject.Properties['autoSleepEnabled']) { $script:autoSleepEnabled = [bool]$cfg.autoSleepEnabled }
        } catch {}
    }

    function Save-Config {
        try {
            @{
                timeText = $script:timeInputText
                seconds = $script:idleThresholdSeconds
                autoSleepEnabled = $script:autoSleepEnabled
            } | ConvertTo-Json | Set-Content -Path $script:configPath -Force
        } catch {}
    }

    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Kryptex Screen Sleep Option"
        Height="26" Width="275"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" ResizeMode="NoResize" Topmost="True">
    <Border Background="#15171F" CornerRadius="4" BorderBrush="#00E676" BorderThickness="1.2" Margin="0">
        <Border.Effect>
            <DropShadowEffect BlurRadius="6" ShadowDepth="1" Opacity="0.45" Color="#000000"/>
        </Border.Effect>
        <Grid Margin="6,0" VerticalAlignment="Center">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/> <!-- Status Dot -->
                <ColumnDefinition Width="Auto"/> <!-- Label -->
                <ColumnDefinition Width="Auto"/> <!-- Timeout input -->
                <ColumnDefinition Width="*"/>    <!-- Spacer -->
                <ColumnDefinition Width="Auto"/> <!-- Toggle Button -->
                <ColumnDefinition Width="Auto"/> <!-- Sleep Now -->
            </Grid.ColumnDefinitions>

            <!-- Status Dot -->
            <Ellipse x:Name="StatusDot" Grid.Column="0" Width="7" Height="7" Fill="#00E676" Margin="0,0,5,0" VerticalAlignment="Center" ToolTip="Screen Auto-Sleep Status"/>

            <!-- Option Label -->
            <TextBlock Grid.Column="1" Text="Sleep:" Foreground="#A0A5B5" FontSize="11" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,5,0"/>

            <!-- Timeout Input Box (Click to edit, Enter to save) -->
            <TextBox x:Name="TimeInput" Grid.Column="2" Text="20 min" Width="50" Height="18"
                     Background="#0D0F14" Foreground="#00E676" FontWeight="SemiBold" FontSize="10.5"
                     BorderBrush="#252936" BorderThickness="1" VerticalContentAlignment="Center"
                     HorizontalContentAlignment="Center" VerticalAlignment="Center"
                     ToolTip="Idle timeout (e.g. '20 min', '15m', '45 sec'). Click to edit, Enter to save.">
                <TextBox.Resources>
                    <Style TargetType="Border">
                        <Setter Property="CornerRadius" Value="3"/>
                    </Style>
                </TextBox.Resources>
            </TextBox>

            <!-- Auto Sleep Toggle Button -->
            <Button x:Name="ToggleBtn" Grid.Column="4" Content="Auto Sleep" Margin="5,0,3,0" Padding="7,1" Height="19"
                    Background="#00C853" Foreground="#FFFFFF" FontWeight="Bold" FontSize="10" BorderThickness="0" Cursor="Hand"
                    ToolTip="Toggle automatic monitor standby while mining ON or OFF">
                <Button.Resources>
                    <Style TargetType="Border">
                        <Setter Property="CornerRadius" Value="3"/>
                    </Style>
                </Button.Resources>
            </Button>

            <!-- Sleep Now Button -->
            <Button x:Name="SleepNowBtn" Grid.Column="5" Content="Sleep Now" Margin="2,0,0,0" Padding="7,1" Height="19"
                    Background="#242834" Foreground="#D0D4E0" FontSize="10" BorderThickness="0" Cursor="Hand"
                    ToolTip="Lock and sleep monitors immediately (Ctrl+Alt+L)">
                <Button.Resources>
                    <Style TargetType="Border">
                        <Setter Property="CornerRadius" Value="3"/>
                    </Style>
                </Button.Resources>
            </Button>
        </Grid>
    </Border>
</Window>
"@

    [System.Xml.XmlReader]$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xaml))
    $script:window = [System.Windows.Markup.XamlReader]::Load($reader)

    $script:statusDot = $script:window.FindName("StatusDot")
    $script:timeInput = $script:window.FindName("TimeInput")
    $script:toggleBtn = $script:window.FindName("ToggleBtn")
    $script:sleepNowBtn = $script:window.FindName("SleepNowBtn")

    $script:timeInput.Text = $script:timeInputText

    function Update-UIState {
        if ($script:autoSleepEnabled) {
            $script:toggleBtn.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#00C853")
            $script:toggleBtn.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FFFFFF")
            $script:statusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#00E676")
        } else {
            $script:toggleBtn.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#343744")
            $script:toggleBtn.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#84899A")
            $script:statusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#5A5E70")
        }
    }
    Update-UIState

    $script:isScreenOff = $false
    $script:wakeGraceUntilMs = 0
    $script:lastIdleCheckMs = 0

    $script:minerProcesses = @(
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

    $script:applyTimeChange = {
        $parsed = Parse-TimeString $script:timeInput.Text
        if ($parsed) {
            $script:idleThresholdSeconds = $parsed.Seconds
            $script:timeInputText = $parsed.Formatted
            $script:timeInput.Text = $parsed.Formatted
            $script:timeInput.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#00E676")
            Write-Log "Idle timeout updated to $($parsed.Formatted) ($($parsed.Seconds)s)."
            Save-Config
        } else {
            $script:timeInput.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FF5252")
            $script:timeInput.Text = $script:timeInputText
        }
    }

    $script:timeInput.Add_GotFocus({
        $script:timeInput.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#00E676")
        $script:timeInput.SelectAll()
    })

    $script:timeInput.Add_LostFocus({
        & $script:applyTimeChange
        $script:timeInput.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#252936")
    })

    $script:timeInput.Add_KeyDown({
        param($sender, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter -or $e.Key -eq [System.Windows.Input.Key]::Return) {
            & $script:applyTimeChange
            [System.Windows.Input.Keyboard]::ClearFocus()
            $e.Handled = $true
        }
    })

    $script:toggleBtn.Add_Click({
        $script:autoSleepEnabled = -not $script:autoSleepEnabled
        Update-UIState
        if ($script:autoSleepEnabled) {
            Write-Log "User enabled Auto Sleep."
        } else {
            Write-Log "User disabled Auto Sleep."
        }
        Save-Config
    })

    # ---- Max performance while screens are asleep (network adapters are never touched) ----
    $script:prevPlanFile = Join-Path $script:baseDir "prev-powerplan.txt"
    $script:maxPerfSettingsApplied = $false
    $script:planSwitchedByUs = $false

    function Get-ActivePlanGuid {
        $o = (& powercfg /getactivescheme 2>$null) -join ' '
        if ($o -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { return $matches[1] }
        return $null
    }

    function Enter-MaxPerformanceAsync {
        try {
            $cur = Get-ActivePlanGuid
            $high = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
            $ultimate = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
            $alreadyMax = ($cur -eq $high -or $cur -eq $ultimate)

            if (-not $alreadyMax) {
                if ($cur) { Set-Content -Path $script:prevPlanFile -Value $cur -Force }
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setactive $high")
                $script:planSwitchedByUs = $true
                $script:maxPerfSettingsApplied = $false
                Write-Log "Max performance power plan engaged for sleep mode (network adapters untouched)."
            } else {
                $script:planSwitchedByUs = $false
            }

            if (-not $script:maxPerfSettingsApplied) {
                $script:maxPerfSettingsApplied = $true
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 0")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 0")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_SLEEP HIBERNATEIDLE 0")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0")
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setdcvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0")
            }
        } catch { Write-Log "Max performance engage failed: $($_.Exception.Message)" }
    }

    function Exit-MaxPerformanceAsync {
        try {
            if ($script:planSwitchedByUs -and (Test-Path $script:prevPlanFile)) {
                $prev = (Get-Content $script:prevPlanFile -Raw).Trim()
                if ($prev) { [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setactive $prev") }
                Remove-Item $script:prevPlanFile -Force -ErrorAction SilentlyContinue
                $script:planSwitchedByUs = $false
                Write-Log "Previous power plan restored."
            } elseif (Test-Path $script:prevPlanFile) {
                Remove-Item $script:prevPlanFile -Force -ErrorAction SilentlyContinue
            }
        } catch { Write-Log "Power plan restore failed: $($_.Exception.Message)" }
    }

    # Recover from a previous crash that left a different power plan saved
    if (Test-Path $script:prevPlanFile) {
        try {
            $stalePrev = (Get-Content $script:prevPlanFile -Raw).Trim()
            $cur = Get-ActivePlanGuid
            if ($stalePrev -and $cur -and $stalePrev -ne $cur) {
                [Win32KryptexBoundV7]::RunHiddenPowerCfg("/setactive $stalePrev")
            }
            Remove-Item $script:prevPlanFile -Force -ErrorAction SilentlyContinue
        } catch {}
    }

    # ---- Non-blocking, deduplicated sleep/wake state machine ----
    $script:isSessionLocked = $false
    $script:ignoreSessionLockUntilMs = 0
    $script:reSleepCount = 0
    $script:lastReSleepMs = 0
    $script:lastReSleepWindowStartMs = 0

    $script:sleepStepTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:sleepStage = 0
    $script:sleepStepTimer.Add_Tick({
        $script:sleepStepTimer.Stop()
        if (-not $script:isScreenOff) { return }
        if ($script:sleepStage -eq 1) {
            # Stage 1: Lock workstation, then wait 750ms for lock screen transition before turning monitors off once
            $script:ignoreSessionLockUntilMs = [Win32KryptexBoundV7]::NowMs() + 5000
            $script:isSessionLocked = $true
            try { [Win32KryptexBoundV7]::LockWorkStation() | Out-Null } catch {}
            $script:sleepStage = 2
            $script:sleepStepTimer.Interval = [TimeSpan]::FromMilliseconds(750)
            $script:sleepStepTimer.Start()
        } elseif ($script:sleepStage -eq 2) {
            $script:sleepStage = 0
            [Win32KryptexBoundV7]::TurnScreenOff($script:ourHwnd)
        }
    })

    $script:reSleepTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:reSleepTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:reSleepTimer.Add_Tick({
        $script:reSleepTimer.Stop()
        $nowMs = [Win32KryptexBoundV7]::NowMs()
        if ($script:isScreenOff -and (-not $script:isSessionLocked) -and (($nowMs - [Win32KryptexBoundV7]::LastKeyPressMs) -gt 1500)) {
            if (($nowMs - $script:lastReSleepWindowStartMs) -gt 30000) {
                $script:reSleepCount = 0
                $script:lastReSleepWindowStartMs = $nowMs
            }
            if ($script:reSleepCount -lt 5) {
                $script:reSleepCount++
                $script:lastReSleepMs = $nowMs
                Write-Log "Display woke without keypress (mouse/background). Putting display back to sleep."
                [Win32KryptexBoundV7]::TurnScreenOff($script:ourHwnd)
            }
        }
    })

    $script:resumeFromSleep = {
        param([string]$reason)
        $script:sleepStepTimer.Stop()
        $script:reSleepTimer.Stop()
        $script:sleepStage = 0
        Write-Log "$reason. Resuming display."
        $script:isScreenOff = $false
        [Win32KryptexBoundV7]::ForceSleepMode = $false
        [Win32KryptexBoundV7]::NotifyDisplayResuming()
        Exit-MaxPerformanceAsync
        [Win32KryptexBoundV7]::ResetActivity()
        $script:wakeGraceUntilMs = [Win32KryptexBoundV7]::NowMs() + 20000
    }

    $script:requestSleep = {
        param([string]$reason, [bool]$lockWorkstation = $false, [bool]$isForce = $false, [int]$initialDelayMs = 450)
        $script:sleepStepTimer.Stop()
        $script:reSleepTimer.Stop()
        try { [Win32KryptexBoundV7]::ShowWindow($script:ourHwnd, 0) | Out-Null } catch {}

        Write-Log "$reason. Entering sleep mode (Lock=$lockWorkstation)."
        $script:isScreenOff = $true
        [Win32KryptexBoundV7]::ScreenSleeping = $true
        [Win32KryptexBoundV7]::ForceSleepMode = $isForce
        $script:reSleepCount = 0
        [Win32KryptexBoundV7]::BeginSleepInputGuard(600)
        Enter-MaxPerformanceAsync

        if ($lockWorkstation) {
            $script:sleepStage = 1
            $script:sleepStepTimer.Interval = [TimeSpan]::FromMilliseconds([Math]::Max(50, $initialDelayMs))
            $script:sleepStepTimer.Start()
        } elseif ($initialDelayMs -gt 0) {
            $script:sleepStage = 2
            $script:sleepStepTimer.Interval = [TimeSpan]::FromMilliseconds($initialDelayMs)
            $script:sleepStepTimer.Start()
        } else {
            $script:sleepStage = 0
            [Win32KryptexBoundV7]::TurnScreenOff($script:ourHwnd)
        }
    }

    $script:sleepNowBtn.Add_Click({
        & $script:requestSleep "User clicked [Sleep Now] (same as Ctrl+Alt+L)" $true $true 450
    })

    $script:helper = New-Object System.Windows.Interop.WindowInteropHelper($script:window)
    $script:ourHwnd = $script:helper.EnsureHandle()
    $script:source = [System.Windows.Interop.HwndSource]::FromHwnd($script:ourHwnd)

    $script:powerNotifyHandle = [Win32KryptexBoundV7]::RegisterInputAndPowerNotifications($script:ourHwnd)
    Write-Log "Raw Input (keyboard-only wake) and display power notifications registered."

    [Win32KryptexBoundV7]::RegisterHotKey($script:ourHwnd, 1, 0x000C, 0x4C) | Out-Null # Win+Shift+L
    [Win32KryptexBoundV7]::RegisterHotKey($script:ourHwnd, 2, 0x0003, 0x4C) | Out-Null # Ctrl+Alt+L
    Write-Log "Hotkeys registered successfully (Win+Shift+L, Ctrl+Alt+L)."

    # Listen for Windows Session Lock / Unlock (Win+L, Start Menu Lock, LockWorkStation)
    $script:sessionSwitchHandler = [Microsoft.Win32.SessionSwitchEventHandler]{
        param($s, $e)
        $nowMs = [Win32KryptexBoundV7]::NowMs()
        if ($e.Reason -eq [Microsoft.Win32.SessionSwitchReason]::SessionLock) {
            $script:isSessionLocked = $true
            if ($nowMs -lt $script:ignoreSessionLockUntilMs -or $script:isScreenOff) {
                return
            }
            & $script:requestSleep "Windows session locked (Win+L / SessionLock)" $false $true 750
        } elseif ($e.Reason -eq [Microsoft.Win32.SessionSwitchReason]::SessionUnlock) {
            $script:isSessionLocked = $false
            if ($script:isScreenOff) {
                & $script:resumeFromSleep "Windows session unlocked"
            }
        }
    }
    [Microsoft.Win32.SystemEvents]::add_SessionSwitch($script:sessionSwitchHandler)

    $script:source.AddHook({
        param($hwnd, $msg, $wParam, $lParam, [ref]$handled)
        if ($msg -eq 0x0312) { # WM_HOTKEY
            $hotkeyId = [int]$wParam
            if ($hotkeyId -eq 2) {
                & $script:requestSleep "Hotkey pressed [Ctrl+Alt+L]" $true $true 450
            } else {
                & $script:requestSleep "Hotkey pressed [Win+Shift+L]" $false $true 450
            }
            $handled = $true
        } elseif ($msg -eq 0x00FF) { # WM_INPUT (Passive Keyboard Raw Input)
            $vk = 0
            if ([Win32KryptexBoundV7]::ProcessRawKeyboardInput($lParam, [ref]$vk)) {
                if ($script:isScreenOff -and (-not $script:isSessionLocked)) {
                    & $script:resumeFromSleep "Keyboard press (VK_$vk)"
                }
            }
        } elseif ($msg -eq 0x0218) { # WM_POWERBROADCAST
            $dispState = 1
            if ([Win32KryptexBoundV7]::ProcessPowerBroadcast($wParam, $lParam, [ref]$dispState)) {
                if ($dispState -eq 1 -and $script:isScreenOff -and (-not $script:isSessionLocked)) {
                    $nowMs = [Win32KryptexBoundV7]::NowMs()
                    if ((($nowMs - [Win32KryptexBoundV7]::LastTurnOffMs) -gt 1500) -and (($nowMs - [Win32KryptexBoundV7]::LastKeyPressMs) -gt 1500)) {
                        if (($nowMs - $script:lastReSleepMs) -gt 2000) {
                            $script:reSleepTimer.Stop()
                            $script:reSleepTimer.Start()
                        }
                    }
                }
            }
        }
    })

    $script:window.Add_Closed({
        try { Exit-MaxPerformanceAsync } catch {}
        try { [Microsoft.Win32.SystemEvents]::remove_SessionSwitch($script:sessionSwitchHandler) } catch {}
        if ($script:powerNotifyHandle -ne [IntPtr]::Zero) {
            try { [Win32KryptexBoundV7]::UnregisterPowerSettingNotification($script:powerNotifyHandle) | Out-Null } catch {}
        }
        [Win32KryptexBoundV7]::StopNativeTracker()
        [Win32KryptexBoundV7]::UnregisterHotKey($script:ourHwnd, 1) | Out-Null
        [Win32KryptexBoundV7]::UnregisterHotKey($script:ourHwnd, 2) | Out-Null
        Write-Log "Kryptex Companion Exited."
    })

    # Start dedicated 250 FPS C# window tracker thread
    [Win32KryptexBoundV7]::StartNativeTracker($script:ourHwnd)

    # Idle & DPMS timer (lightweight check every 250ms)
    $script:timer = New-Object System.Windows.Threading.DispatcherTimer
    $script:timer.Interval = [TimeSpan]::FromMilliseconds(250)

    $script:lastVideoPlayingLogMs = 0

    $script:timer.Add_Tick({
        try {
            $nowMs = [Win32KryptexBoundV7]::NowMs()

            if ($script:isScreenOff) {
                # Fallback keyboard-only poll while sleeping (mouse never wakes)
                if (-not $script:isSessionLocked) {
                    $triggerReason = ""
                    if ([Win32KryptexBoundV7]::CheckKeyboardWake([ref]$triggerReason)) {
                        & $script:resumeFromSleep $triggerReason
                    }
                }
                return
            }

            [Win32KryptexBoundV7]::PollAwakeActivity()

            if ($script:autoSleepEnabled -and ($nowMs -gt $script:wakeGraceUntilMs)) {
                if (($nowMs - $script:lastIdleCheckMs) -ge 2000) {
                    $script:lastIdleCheckMs = $nowMs

                    $miners = Get-Process -Name $script:minerProcesses -ErrorAction SilentlyContinue
                    if ($miners) {
                        $idleSec = [Win32KryptexBoundV7]::GetIdleSeconds()

                        if ($idleSec -ge $script:idleThresholdSeconds) {
                            # Verify whether a video (YouTube, browser video/audio) is currently playing
                            $videoStatus = Test-IsVideoOrAudioPlaying
                            if ($videoStatus.IsPlaying) {
                                # Prevent auto-sleep while YouTube/video is playing; reset activity tick so user is not interrupted
                                [Win32KryptexBoundV7]::ResetActivity()
                                if (($nowMs - $script:lastVideoPlayingLogMs) -gt 60000) {
                                    Write-Log "Idle threshold reached ($($script:idleThresholdSeconds)s), but sleep deferred because $($videoStatus.Source) is active."
                                    $script:lastVideoPlayingLogMs = $nowMs
                                }
                            } else {
                                & $script:requestSleep "Idle threshold ($($script:idleThresholdSeconds)s) reached while mining" $false $false 0
                            }
                        }
                    }
                }
            }
        } catch {
            Write-Log "IDLE TICK ERROR: $($_.Exception.Message)"
        }
    })

    $script:app = New-Object System.Windows.Application
    $script:app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

    $script:window.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
    $script:window.Left = -32000
    $script:window.Top = -32000

    $script:timer.Start()

    $script:app.Run($script:window) | Out-Null
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)`n$($_.ScriptStackTrace)"
}
