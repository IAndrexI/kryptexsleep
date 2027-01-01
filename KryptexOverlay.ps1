# KryptexOverlay.ps1
# Bound Kryptex Screen Auto-Sleep Companion
# - Native 250 FPS C# window tracking thread (moves instantaneously as fast as Kryptex is dragged)
# - Positioned 235px left of right border so Minimize, Maximize, and Close buttons remain 100% visible
# - Automatically hides when a different window is on top, when Kryptex is minimized, or when Kryptex is closed
# - Auto-switches to interactive WinSta0\Default desktop if launched from an isolated session
# - DPMS Display standby (monitors sleep, GPUs continue mining at 100% capacity)
# - Real-idle detection: filtered mouse cursor displacement (> 8px) & passive keyboard Raw Input
# - Keyboard-only wake from sleep (mouse bumps/clicks do not wake display; auto re-sleeps if woken without keypress)
# - Embedded Phone Remote HTTP server & PWA (LAN + Tailscale) on port 8765 with token auth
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
    if (-not ([System.Management.Automation.PSTypeName]'Win32KryptexBoundV8').Type) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public class Win32KryptexBoundV8 {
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

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PHYSICAL_MONITOR {
        public IntPtr hPhysicalMonitor;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szPhysicalMonitorDescription;
    }
    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);
    [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);
    [DllImport("dxva2.dll", SetLastError = true)] public static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, out uint pdwNumberOfPhysicalMonitors);
    [DllImport("dxva2.dll", SetLastError = true)] public static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, uint dwPhysicalMonitorArraySize, [Out] PHYSICAL_MONITOR[] pPhysicalMonitorArray);
    [DllImport("dxva2.dll", SetLastError = true)] public static extern bool DestroyPhysicalMonitors(uint dwPhysicalMonitorArraySize, [In] PHYSICAL_MONITOR[] pPhysicalMonitorArray);
    [DllImport("dxva2.dll", SetLastError = true)] public static extern bool SetVCPFeature(IntPtr hMonitor, byte bVCPCode, uint dwNewValue);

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

    // ---- Programmatic Monitor Wake (SendInput + SC_MONITORPOWER + SetThreadExecutionState) ----
    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT {
        public uint type;
        public MOUSEINPUT mi;
    }

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct REASON_CONTEXT {
        public uint Version;
        public uint Flags;
        public string SimpleReasonString;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr PowerCreateRequest(ref REASON_CONTEXT Context);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool PowerSetRequest(IntPtr PowerRequest, int RequestType);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool PowerClearRequest(IntPtr PowerRequest, int RequestType);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    public static List<RECT> EnterDdcStandby() {
        List<RECT> fallbackRects = new List<RECT>();
        try { SetThreadExecutionState(0x80000002); } catch {} // ES_CONTINUOUS | ES_DISPLAY_REQUIRED
        try {
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr d) => {
                bool ok = false;
                uint count = 0;
                if (GetNumberOfPhysicalMonitorsFromHMONITOR(hMon, out count) && count > 0) {
                    PHYSICAL_MONITOR[] arr = new PHYSICAL_MONITOR[count];
                    if (GetPhysicalMonitorsFromHMONITOR(hMon, count, arr)) {
                        try {
                            bool allOk = true;
                            for (int i = 0; i < count; i++) {
                                if (!SetVCPFeature(arr[i].hPhysicalMonitor, 0xD6, 0x02)) {
                                    allOk = false;
                                }
                            }
                            ok = allOk;
                        } finally {
                            DestroyPhysicalMonitors(count, arr);
                        }
                    }
                }
                if (!ok) {
                    fallbackRects.Add(r);
                }
                return true;
            }, IntPtr.Zero);
        } catch {}
        return fallbackRects;
    }

    public static void ExitDdcStandby() {
        try { SetThreadExecutionState(0x80000000); } catch {} // ES_CONTINUOUS
        try {
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr d) => {
                uint count = 0;
                if (GetNumberOfPhysicalMonitorsFromHMONITOR(hMon, out count) && count > 0) {
                    PHYSICAL_MONITOR[] arr = new PHYSICAL_MONITOR[count];
                    if (GetPhysicalMonitorsFromHMONITOR(hMon, count, arr)) {
                        try {
                            for (int i = 0; i < count; i++) {
                                SetVCPFeature(arr[i].hPhysicalMonitor, 0xD6, 0x01);
                            }
                        } finally {
                            DestroyPhysicalMonitors(count, arr);
                        }
                    }
                }
                return true;
            }, IntPtr.Zero);
        } catch {}
    }

    public static void WakeScreen(IntPtr ourHwnd) {
        ScreenSleeping = false;
        CurrentDisplayState = 1;
        long now = NowMs();
        LastKeyPressMs = now;
        lastActivityMs = now;
        wakeStabilizeUntilMs = now + 3000;

        try {
            INPUT[] inputs = new INPUT[2];
            inputs[0].type = 0; // INPUT_MOUSE
            inputs[0].mi.dx = 0;
            inputs[0].mi.dy = 1;
            inputs[0].mi.dwFlags = 0x0001; // MOUSEEVENTF_MOVE
            inputs[1].type = 0;
            inputs[1].mi.dx = 0;
            inputs[1].mi.dy = -1;
            inputs[1].mi.dwFlags = 0x0001;
            SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT)));
        } catch {}

        try {
            if (ourHwnd != IntPtr.Zero) {
                DefWindowProc(ourHwnd, 0x0112, (IntPtr)0xF170, (IntPtr)(-1));
            }
        } catch {}

        ThreadPool.QueueUserWorkItem(_ => {
            IntPtr hReq = IntPtr.Zero;
            try {
                SetThreadExecutionState(0x80000003); // ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED
                REASON_CONTEXT ctx = new REASON_CONTEXT();
                ctx.Version = 0; // POWER_REQUEST_CONTEXT_VERSION
                ctx.Flags = 1;   // POWER_REQUEST_CONTEXT_SIMPLE_STRING
                ctx.SimpleReasonString = "Kryptex Sleep Remote Wake";
                hReq = PowerCreateRequest(ref ctx);
                if (hReq != IntPtr.Zero && hReq != (IntPtr)(-1)) {
                    PowerSetRequest(hReq, 0); // PowerRequestDisplayRequired
                }
                Thread.Sleep(1500);
            } catch {}
            finally {
                try {
                    if (hReq != IntPtr.Zero && hReq != (IntPtr)(-1)) {
                        PowerClearRequest(hReq, 0);
                        CloseHandle(hReq);
                    }
                } catch {}
                try { SetThreadExecutionState(0x80000000); } catch {} // ES_CONTINUOUS (release)
            }
        });
    }

    // ---- Embedded Thread-Safe Phone Remote HTTP Server (TcpListener, zero Admin/URLACL) ----
    public class RemoteCommand {
        public string Action;
        public string Param;
        public ManualResetEventSlim Done = new ManualResetEventSlim(false);
    }

    public static ConcurrentQueue<RemoteCommand> RemoteQueue = new ConcurrentQueue<RemoteCommand>();
    public static volatile string RemoteStatusJson = "{}";
    public static volatile string RemoteToken = "";
    public static volatile string PhoneUiPath = "";
    public static volatile string PairUrlsJson = "{}";
    public static volatile string RemoteServerError = "";

    private static TcpListener remoteListener = null;
    private static Thread remoteThread = null;
    private static volatile bool remoteRunning = false;

    public static string GenerateRandomToken() {
        byte[] bytes = new byte[18];
        using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) {
            rng.GetBytes(bytes);
        }
        return Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=');
    }

    private static string GenerateNonce() {
        byte[] bytes = new byte[16];
        using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) {
            rng.GetBytes(bytes);
        }
        return Convert.ToBase64String(bytes);
    }

    private static bool FixedTimeEquals(string a, string b) {
        if (string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b)) return false;
        byte[] ba = Encoding.UTF8.GetBytes(a);
        byte[] bb = Encoding.UTF8.GetBytes(b);
        int diff = ba.Length ^ bb.Length;
        int len = Math.Min(ba.Length, bb.Length);
        for (int i = 0; i < len; i++) {
            diff |= ba[i] ^ bb[i];
        }
        return diff == 0;
    }

    private static string JsonEscape(string s) {
        if (s == null) return "";
        return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "\\r").Replace("\n", "\\n").Replace("<", "\\u003c").Replace(">", "\\u003e");
    }

    private static string HtmlEncode(string s) {
        if (string.IsNullOrEmpty(s)) return "";
        return WebUtility.HtmlEncode(s);
    }

    public static bool StartRemoteServer(int port, string token, string uiHtmlPath) {
        StopRemoteServer();
        RemoteToken = token ?? "";
        PhoneUiPath = uiHtmlPath ?? "";
        RemoteServerError = "";

        try {
            remoteListener = new TcpListener(IPAddress.Any, port);
            remoteListener.Start();
            remoteRunning = true;
        } catch (Exception ex) {
            RemoteServerError = ex.Message;
            remoteListener = null;
            remoteRunning = false;
            return false;
        }

        remoteThread = new Thread(() => {
            while (remoteRunning) {
                try {
                    TcpClient client = remoteListener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(_ => HandleRemoteClient(client));
                } catch {
                    if (!remoteRunning) break;
                    Thread.Sleep(50);
                }
            }
        });
        remoteThread.IsBackground = true;
        remoteThread.Start();
        return true;
    }

    public static void StopRemoteServer() {
        remoteRunning = false;
        try {
            if (remoteListener != null) {
                remoteListener.Stop();
                remoteListener = null;
            }
        } catch {}
    }

    private static Dictionary<string, string> ParseQueryString(string query) {
        Dictionary<string, string> map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrEmpty(query)) return map;
        string q = query.StartsWith("?") ? query.Substring(1) : query;
        foreach (string part in q.Split('&')) {
            if (string.IsNullOrEmpty(part)) continue;
            int idx = part.IndexOf('=');
            if (idx > 0) {
                string k = Uri.UnescapeDataString(part.Substring(0, idx).Replace('+', ' '));
                string v = Uri.UnescapeDataString(part.Substring(idx + 1).Replace('+', ' '));
                map[k] = v;
            } else {
                map[Uri.UnescapeDataString(part.Replace('+', ' '))] = "";
            }
        }
        return map;
    }

    private static string ExtractCookie(string cookieHeader, string name) {
        if (string.IsNullOrEmpty(cookieHeader)) return "";
        foreach (string part in cookieHeader.Split(';')) {
            string trimmed = part.Trim();
            int idx = trimmed.IndexOf('=');
            if (idx > 0) {
                string k = trimmed.Substring(0, idx).Trim();
                if (string.Equals(k, name, StringComparison.Ordinal)) {
                    return trimmed.Substring(idx + 1).Trim();
                }
            }
        }
        return "";
    }

    private static string ExtractJsonStringField(string json, string field) {
        if (string.IsNullOrEmpty(json)) return "";
        Match m = Regex.Match(json, "\"" + Regex.Escape(field) + "\"\\s*:\\s*\"([^\"]*)\"", RegexOptions.IgnoreCase);
        return m.Success ? m.Groups[1].Value : "";
    }

    private static string ExtractJsonBoolField(string json, string field) {
        if (string.IsNullOrEmpty(json)) return "";
        Match m = Regex.Match(json, "\"" + Regex.Escape(field) + "\"\\s*:\\s*(true|false)", RegexOptions.IgnoreCase);
        return m.Success ? m.Groups[1].Value.ToLowerInvariant() : "";
    }

    private static void SendHttpResponse(NetworkStream stream, int statusCode, string statusText, string contentType, string body, List<string> extraHeaders) {
        byte[] bodyBytes = Encoding.UTF8.GetBytes(body ?? "");
        StringBuilder sb = new StringBuilder();
        sb.Append("HTTP/1.1 ").Append(statusCode).Append(' ').Append(statusText).Append("\r\n");
        sb.Append("Content-Type: ").Append(contentType).Append("\r\n");
        sb.Append("Content-Length: ").Append(bodyBytes.Length).Append("\r\n");
        sb.Append("X-Content-Type-Options: nosniff\r\n");
        sb.Append("X-Frame-Options: DENY\r\n");
        sb.Append("Referrer-Policy: no-referrer\r\n");
        sb.Append("Permissions-Policy: camera=(), geolocation=(), microphone=()\r\n");
        sb.Append("Cross-Origin-Resource-Policy: same-origin\r\n");
        sb.Append("Cache-Control: no-store\r\n");
        sb.Append("Connection: close\r\n");
        if (extraHeaders != null) {
            foreach (string h in extraHeaders) {
                sb.Append(h).Append("\r\n");
            }
        }
        sb.Append("\r\n");
        byte[] headerBytes = Encoding.ASCII.GetBytes(sb.ToString());
        stream.Write(headerBytes, 0, headerBytes.Length);
        if (bodyBytes.Length > 0) {
            stream.Write(bodyBytes, 0, bodyBytes.Length);
        }
        stream.Flush();
    }

    private static string BuildCspHeader(string nonce) {
        return "Content-Security-Policy: default-src 'self'; script-src 'nonce-" + nonce + "'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'";
    }

    private static string BuildLoginHtml(string nonce, bool badToken) {
        string errHtml = badToken ? "<p class=\"err\">Invalid access token. Try again or use the pairing link from your PC.</p>" : "";
        return "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">"
            + "<meta name=\"color-scheme\" content=\"dark light\">"
            + "<title>Kryptex Sleep - Pair Phone</title>"
            + "<style>:root{color-scheme:dark light;background:#0d0f14;color:#eef1f7;font-family:system-ui,-apple-system,sans-serif;}"
            + "body{margin:0;min-block-size:100dvh;display:flex;align-items:center;justify-content:center;padding:1.25rem;}"
            + ".card{inline-size:100%;max-inline-size:24rem;background:#15171f;border:1px solid #2a2f3f;border-radius:14px;padding:1.25rem;display:flex;flex-direction:column;gap:0.9rem;}"
            + "h1{margin:0;font-size:1.25rem;}p{margin:0;color:#9aa2b5;font-size:0.9rem;}.err{color:#ff5252;font-weight:600;}"
            + "input{min-block-size:48px;border-radius:10px;border:1px solid #2a2f3f;background:#0d0f14;color:#eef1f7;padding:0.5rem 0.75rem;font-size:1rem;inline-size:100%;box-sizing:border-box;}"
            + "button{min-block-size:48px;border-radius:10px;border:0;background:#00e676;color:#062112;font-size:1rem;font-weight:700;cursor:pointer;}</style>"
            + "</head><body><main class=\"card\"><h1>Kryptex Sleep</h1>"
            + "<p>Open the pairing link from Open-PhoneRemote.bat on your PC, or enter the access token below.</p>"
            + errHtml
            + "<form method=\"POST\" action=\"/auth\" style=\"display:flex;flex-direction:column;gap:0.75rem;\">"
            + "<input name=\"token\" type=\"password\" placeholder=\"Access token\" autocomplete=\"off\" required>"
            + "<button type=\"submit\">Pair Device</button></form></main>"
            + "<script nonce=\"" + nonce + "\"></script></body></html>";
    }

    private static string BuildPairHtml(string nonce) {
        string json = PairUrlsJson ?? "{}";
        string host = ExtractJsonStringField(json, "host");
        string tsUrl = ExtractJsonStringField(json, "tailscaleUrl");
        string lanUrl = ExtractJsonStringField(json, "lanUrl");
        string tsToggle = ExtractJsonStringField(json, "tailscaleToggle");
        string lanToggle = ExtractJsonStringField(json, "lanToggle");
        string token = ExtractJsonStringField(json, "token");

        StringBuilder sb = new StringBuilder();
        sb.Append("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">");
        sb.Append("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">");
        sb.Append("<meta name=\"color-scheme\" content=\"dark light\">");
        sb.Append("<title>Kryptex Sleep - Phone Pairing</title>");
        sb.Append("<style>:root{color-scheme:dark light;background:#0d0f14;color:#eef1f7;font-family:system-ui,-apple-system,sans-serif;}");
        sb.Append("body{margin:0;padding:2rem 1rem;display:flex;justify-content:center;}");
        sb.Append(".wrap{inline-size:100%;max-inline-size:44rem;display:flex;flex-direction:column;gap:1rem;}");
        sb.Append(".card{background:#15171f;border:1px solid #2a2f3f;border-radius:14px;padding:1.25rem;display:flex;flex-direction:column;gap:0.65rem;}");
        sb.Append("h1,h2{margin:0;}p{margin:0;color:#9aa2b5;font-size:0.9rem;}");
        sb.Append(".row{display:flex;gap:0.5rem;align-items:center;flex-wrap:wrap;}");
        sb.Append("code{flex:1 1 20rem;min-inline-size:0;background:#0d0f14;border:1px solid #2a2f3f;border-radius:8px;padding:0.55rem 0.7rem;color:#00e676;overflow-wrap:anywhere;font-size:0.86rem;}");
        sb.Append("button{min-block-size:40px;padding:0.4rem 0.9rem;border-radius:8px;border:0;background:#00e676;color:#062112;font-weight:700;cursor:pointer;}</style></head><body><main class=\"wrap\">");
        sb.Append("<h1>Kryptex Sleep - Phone Pairing (").Append(HtmlEncode(host)).Append(")</h1>");
        sb.Append("<p>This page is accessible only from this PC. Copy a link below to your phone browser and choose Add to Home Screen.</p>");

        if (!string.IsNullOrEmpty(tsUrl)) {
            sb.Append("<section class=\"card\"><h2>Tailscale URL (works anywhere)</h2>");
            sb.Append("<div class=\"row\"><code id=\"u1\">").Append(HtmlEncode(tsUrl)).Append("</code><button type=\"button\" data-copy=\"u1\">Copy</button></div>");
            sb.Append("<p>1-Tap POST Toggle Shortcut:</p>");
            sb.Append("<div class=\"row\"><code id=\"u2\">").Append(HtmlEncode(tsToggle)).Append("</code><button type=\"button\" data-copy=\"u2\">Copy</button></div></section>");
        }
        if (!string.IsNullOrEmpty(lanUrl)) {
            sb.Append("<section class=\"card\"><h2>Home Wi-Fi (LAN) URL</h2>");
            sb.Append("<div class=\"row\"><code id=\"u3\">").Append(HtmlEncode(lanUrl)).Append("</code><button type=\"button\" data-copy=\"u3\">Copy</button></div>");
            sb.Append("<p>1-Tap POST Toggle Shortcut:</p>");
            sb.Append("<div class=\"row\"><code id=\"u4\">").Append(HtmlEncode(lanToggle)).Append("</code><button type=\"button\" data-copy=\"u4\">Copy</button></div></section>");
        }
        sb.Append("<section class=\"card\"><h2>Access Token (for X-Auth-Token header)</h2>");
        sb.Append("<div class=\"row\"><code id=\"tok\">").Append(HtmlEncode(token)).Append("</code><button type=\"button\" data-copy=\"tok\">Copy</button></div></section>");
        sb.Append("<script nonce=\"").Append(nonce).Append("\">");
        sb.Append("document.querySelectorAll('button[data-copy]').forEach(function(b){b.addEventListener('click',function(){var el=document.getElementById(b.getAttribute('data-copy'));if(!el||!navigator.clipboard)return;navigator.clipboard.writeText(el.textContent).then(function(){var old=b.textContent;b.textContent='Copied';setTimeout(function(){b.textContent=old;},1500);});});});");
        sb.Append("</script></main></body></html>");
        return sb.ToString();
    }

    private static void HandleRemoteClient(TcpClient client) {
        using (client) {
            try {
                client.ReceiveTimeout = 4000;
                client.SendTimeout = 4000;
                NetworkStream stream = client.GetStream();

                // Read headers up to 16 KB
                List<byte> rawBytes = new List<byte>(1024);
                byte[] tmp = new byte[1024];
                int headerEnd = -1;
                while (rawBytes.Count < 16384) {
                    int n = stream.Read(tmp, 0, tmp.Length);
                    if (n <= 0) break;
                    for (int i = 0; i < n; i++) rawBytes.Add(tmp[i]);
                    if (rawBytes.Count >= 4) {
                        for (int i = Math.Max(0, rawBytes.Count - n - 3); i <= rawBytes.Count - 4; i++) {
                            if (rawBytes[i] == 13 && rawBytes[i + 1] == 10 && rawBytes[i + 2] == 13 && rawBytes[i + 3] == 10) {
                                headerEnd = i;
                                break;
                            }
                        }
                    }
                    if (headerEnd >= 0) break;
                }
                if (headerEnd < 0) return;

                byte[] allInitial = rawBytes.ToArray();
                string headerText = Encoding.ASCII.GetString(allInitial, 0, headerEnd);
                string[] lines = headerText.Split(new string[] { "\r\n" }, StringSplitOptions.None);
                if (lines.Length == 0) return;

                string[] reqParts = lines[0].Split(' ');
                if (reqParts.Length < 2) return;
                string method = reqParts[0].ToUpperInvariant();
                string rawTarget = reqParts[1];

                string path = rawTarget;
                string query = "";
                int qIdx = rawTarget.IndexOf('?');
                if (qIdx >= 0) {
                    path = rawTarget.Substring(0, qIdx);
                    query = rawTarget.Substring(qIdx);
                }

                Dictionary<string, string> headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 1; i < lines.Length; i++) {
                    int colon = lines[i].IndexOf(':');
                    if (colon > 0) {
                        headers[lines[i].Substring(0, colon).Trim()] = lines[i].Substring(colon + 1).Trim();
                    }
                }

                int contentLength = 0;
                if (headers.ContainsKey("Content-Length")) {
                    int.TryParse(headers["Content-Length"], out contentLength);
                }
                if (contentLength > 16384) {
                    SendHttpResponse(stream, 413, "Payload Too Large", "application/json", "{\"error\":\"Payload too large\"}", null);
                    return;
                }

                int bodyStart = headerEnd + 4;
                int alreadyRead = allInitial.Length - bodyStart;
                byte[] bodyBuf = new byte[Math.Max(0, contentLength)];
                if (contentLength > 0) {
                    int copyLen = Math.Min(alreadyRead, contentLength);
                    if (copyLen > 0) Array.Copy(allInitial, bodyStart, bodyBuf, 0, copyLen);
                    int offset = copyLen;
                    while (offset < contentLength) {
                        int n = stream.Read(bodyBuf, offset, contentLength - offset);
                        if (n <= 0) break;
                        offset += n;
                    }
                }
                string body = contentLength > 0 ? Encoding.UTF8.GetString(bodyBuf) : "";

                // Static PWA assets (no auth required)
                if (method == "GET" && path == "/manifest.json") {
                    string manifest = "{\"name\":\"Kryptex Sleep\",\"short_name\":\"Kryptex Sleep\",\"start_url\":\"/\",\"display\":\"standalone\",\"background_color\":\"#0d0f14\",\"theme_color\":\"#0d0f14\",\"icons\":[{\"src\":\"/icon.svg\",\"sizes\":\"any\",\"type\":\"image/svg+xml\",\"purpose\":\"any maskable\"}]}";
                    SendHttpResponse(stream, 200, "OK", "application/manifest+json; charset=utf-8", manifest, null);
                    return;
                }
                if (method == "GET" && path == "/icon.svg") {
                    string svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 128 128\"><rect width=\"128\" height=\"128\" rx=\"28\" fill=\"#15171f\"/><rect x=\"4\" y=\"4\" width=\"120\" height=\"120\" rx=\"24\" fill=\"none\" stroke=\"#00e676\" stroke-width=\"6\"/><path d=\"M79 34a31 31 0 1 0 15 58 26 26 0 1 1-15-58z\" fill=\"#00e676\"/></svg>";
                    SendHttpResponse(stream, 200, "OK", "image/svg+xml; charset=utf-8", svg, null);
                    return;
                }

                // Loopback-only desktop pairing page
                if (method == "GET" && path == "/pair") {
                    IPEndPoint rep = client.Client.RemoteEndPoint as IPEndPoint;
                    if (rep == null || !IPAddress.IsLoopback(rep.Address)) {
                        SendHttpResponse(stream, 403, "Forbidden", "text/plain; charset=utf-8", "Forbidden: local PC only.", null);
                        return;
                    }
                    string pairNonce = GenerateNonce();
                    List<string> hdrs = new List<string> { BuildCspHeader(pairNonce) };
                    SendHttpResponse(stream, 200, "OK", "text/html; charset=utf-8", BuildPairHtml(pairNonce), hdrs);
                    return;
                }

                Dictionary<string, string> queryMap = ParseQueryString(query);
                string queryToken = queryMap.ContainsKey("token") ? queryMap["token"] : "";
                string headerToken = "";
                if (headers.ContainsKey("X-Auth-Token")) headerToken = headers["X-Auth-Token"];
                else if (headers.ContainsKey("Authorization") && headers["Authorization"].StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) {
                    headerToken = headers["Authorization"].Substring(7).Trim();
                }
                string cookieToken = headers.ContainsKey("Cookie") ? ExtractCookie(headers["Cookie"], "kryptex_auth") : "";

                bool queryValid = FixedTimeEquals(queryToken, RemoteToken);
                bool isAuthed = queryValid || FixedTimeEquals(headerToken, RemoteToken) || FixedTimeEquals(cookieToken, RemoteToken);

                // Exchange ?token= on GET / for HttpOnly cookie and redirect to clean URL
                if (method == "GET" && path == "/" && queryValid) {
                    List<string> hdrs = new List<string> {
                        "Set-Cookie: kryptex_auth=" + RemoteToken + "; HttpOnly; SameSite=Lax; Path=/; Max-Age=31536000",
                        "Location: /"
                    };
                    SendHttpResponse(stream, 302, "Found", "text/plain; charset=utf-8", "Redirecting...", hdrs);
                    return;
                }

                if (method == "POST" && path == "/auth") {
                    string submitted = "";
                    if (headers.ContainsKey("Content-Type") && headers["Content-Type"].IndexOf("application/json", StringComparison.OrdinalIgnoreCase) >= 0) {
                        submitted = ExtractJsonStringField(body, "token");
                    } else {
                        Dictionary<string, string> form = ParseQueryString(body);
                        if (form.ContainsKey("token")) submitted = form["token"];
                    }
                    if (FixedTimeEquals(submitted, RemoteToken)) {
                        List<string> hdrs = new List<string> {
                            "Set-Cookie: kryptex_auth=" + RemoteToken + "; HttpOnly; SameSite=Lax; Path=/; Max-Age=31536000",
                            "Location: /"
                        };
                        if (headers.ContainsKey("Accept") && headers["Accept"].IndexOf("application/json", StringComparison.OrdinalIgnoreCase) >= 0) {
                            hdrs.RemoveAt(1);
                            SendHttpResponse(stream, 200, "OK", "application/json; charset=utf-8", "{\"ok\":true}", hdrs);
                        } else {
                            SendHttpResponse(stream, 302, "Found", "text/plain; charset=utf-8", "OK", hdrs);
                        }
                    } else {
                        string loginNonce = GenerateNonce();
                        List<string> hdrs = new List<string> { BuildCspHeader(loginNonce) };
                        SendHttpResponse(stream, 401, "Unauthorized", "text/html; charset=utf-8", BuildLoginHtml(loginNonce, true), hdrs);
                    }
                    return;
                }

                if (method == "GET" && path == "/") {
                    string nonce = GenerateNonce();
                    List<string> hdrs = new List<string> { BuildCspHeader(nonce) };
                    if (!isAuthed) {
                        SendHttpResponse(stream, 200, "OK", "text/html; charset=utf-8", BuildLoginHtml(nonce, false), hdrs);
                        return;
                    }
                    if (string.IsNullOrEmpty(PhoneUiPath) || !File.Exists(PhoneUiPath)) {
                        SendHttpResponse(stream, 500, "Internal Server Error", "text/plain; charset=utf-8", "phone-ui.html not found.", null);
                        return;
                    }
                    string html = File.ReadAllText(PhoneUiPath, Encoding.UTF8).Replace("{{NONCE}}", nonce);
                    SendHttpResponse(stream, 200, "OK", "text/html; charset=utf-8", html, hdrs);
                    return;
                }

                // API Routes
                bool isActionRoute = (path == "/api/toggle-sleep" || path == "/api/sleep" || path == "/api/wake"
                    || path == "/api/restart" || path == "/api/standby-mode" || path == "/api/toggle-autosleep" || path == "/api/lock-pref" || path == "/api/timeout");

                if (path == "/api/status" || isActionRoute) {
                    if (!isAuthed) {
                        SendHttpResponse(stream, 401, "Unauthorized", "application/json; charset=utf-8", "{\"error\":\"Unauthorized\"}", null);
                        return;
                    }
                    if (path == "/api/status") {
                        if (method != "GET") {
                            SendHttpResponse(stream, 405, "Method Not Allowed", "application/json; charset=utf-8", "{\"error\":\"Method Not Allowed\"}", new List<string> { "Allow: GET" });
                            return;
                        }
                        SendHttpResponse(stream, 200, "OK", "application/json; charset=utf-8", RemoteStatusJson ?? "{}", null);
                        return;
                    }
                    if (method != "POST") {
                        SendHttpResponse(stream, 405, "Method Not Allowed", "application/json; charset=utf-8", "{\"error\":\"Method Not Allowed\"}", new List<string> { "Allow: POST" });
                        return;
                    }

                    string action = path.Substring(5); // strip "/api/"
                    string param = "";
                    if (action == "toggle-sleep" || action == "sleep") {
                        param = ExtractJsonBoolField(body, "lock");
                    } else if (action == "lock-pref") {
                        param = ExtractJsonBoolField(body, "lockOnRemoteSleep");
                    } else if (action == "standby-mode") {
                        param = ExtractJsonBoolField(body, "standbyMode");
                    } else if (action == "timeout") {
                        param = ExtractJsonStringField(body, "timeText");
                    }

                    RemoteCommand cmd = new RemoteCommand { Action = action, Param = param };
                    RemoteQueue.Enqueue(cmd);
                    cmd.Done.Wait(1800);
                    SendHttpResponse(stream, 200, "OK", "application/json; charset=utf-8", RemoteStatusJson ?? "{}", null);
                    return;
                }

                SendHttpResponse(stream, 404, "Not Found", "application/json; charset=utf-8", "{\"error\":\"Not Found\"}", null);
            } catch {}
        }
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

    $curDesk = [Win32KryptexBoundV8]::GetCurrentDesktopName()
    if ($curDesk -and ($curDesk -ne "Default")) {
        $newPid = [Win32KryptexBoundV8]::RelaunchOnDefaultDesktop($MyInvocation.MyCommand.Path, $script:baseDir)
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
            if ([Win32KryptexBoundV8]::IsBrowserAudioAudible([ref]$activeApp)) {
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
    $script:remoteEnabled = $true
    $script:remotePort = 8765
    $script:remoteToken = ""
    $script:lockOnRemoteSleep = $true
    $script:standbyMode = $true

    if (Test-Path $script:configPath) {
        try {
            $cfg = Get-Content $script:configPath -Raw | ConvertFrom-Json
            if ($cfg.timeText) { $script:timeInputText = $cfg.timeText }
            if ($cfg.seconds) { $script:idleThresholdSeconds = [int]$cfg.seconds }
            if ($cfg.PSObject.Properties['autoSleepEnabled']) { $script:autoSleepEnabled = [bool]$cfg.autoSleepEnabled }
            if ($cfg.PSObject.Properties['remoteEnabled']) { $script:remoteEnabled = [bool]$cfg.remoteEnabled }
            if ($cfg.PSObject.Properties['remotePort'] -and [int]$cfg.remotePort -gt 0) { $script:remotePort = [int]$cfg.remotePort }
            if ($cfg.PSObject.Properties['remoteToken'] -and $cfg.remoteToken) { $script:remoteToken = [string]$cfg.remoteToken }
            if ($cfg.PSObject.Properties['lockOnRemoteSleep']) { $script:lockOnRemoteSleep = [bool]$cfg.lockOnRemoteSleep }
            if ($cfg.PSObject.Properties['standbyMode']) { $script:standbyMode = [bool]$cfg.standbyMode }
        } catch {}
    }

    function Save-Config {
        try {
            @{
                timeText = $script:timeInputText
                seconds = $script:idleThresholdSeconds
                autoSleepEnabled = $script:autoSleepEnabled
                remoteEnabled = $script:remoteEnabled
                remotePort = $script:remotePort
                remoteToken = $script:remoteToken
                lockOnRemoteSleep = $script:lockOnRemoteSleep
                standbyMode = $script:standbyMode
            } | ConvertTo-Json | Set-Content -Path $script:configPath -Force
        } catch {}
    }

    if (-not $script:remoteToken) {
        $script:remoteToken = [Win32KryptexBoundV8]::GenerateRandomToken()
        Save-Config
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
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setactive $high")
                $script:planSwitchedByUs = $true
                $script:maxPerfSettingsApplied = $false
                Write-Log "Max performance power plan engaged for sleep mode (network adapters untouched)."
            } else {
                $script:planSwitchedByUs = $false
            }

            if (-not $script:maxPerfSettingsApplied) {
                $script:maxPerfSettingsApplied = $true
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 0")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 0")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT SUB_SLEEP HIBERNATEIDLE 0")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0")
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setdcvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0")
            }
        } catch { Write-Log "Max performance engage failed: $($_.Exception.Message)" }
    }

    function Exit-MaxPerformanceAsync {
        try {
            if ($script:planSwitchedByUs -and (Test-Path $script:prevPlanFile)) {
                $prev = (Get-Content $script:prevPlanFile -Raw).Trim()
                if ($prev) { [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setactive $prev") }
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
                [Win32KryptexBoundV8]::RunHiddenPowerCfg("/setactive $stalePrev")
            }
            Remove-Item $script:prevPlanFile -Force -ErrorAction SilentlyContinue
        } catch {}
    }

    # ---- Non-blocking, deduplicated sleep/wake state machine ----
    $script:isSessionLocked = $false
    $script:restartPending = $false
    $script:inStandbyMode = $false
    $script:blackOverlayWindows = New-Object System.Collections.ArrayList

    function Show-BlackStandbyFallback {
        param($rects)
        Close-BlackStandbyFallback
        foreach ($r in $rects) {
            try {
                $w = New-Object System.Windows.Window
                $w.WindowStyle = [System.Windows.WindowStyle]::None
                $w.ResizeMode = [System.Windows.ResizeMode]::NoResize
                $w.Background = [System.Windows.Media.Brushes]::Black
                $w.Topmost = $true
                $w.ShowInTaskbar = $false
                $w.Cursor = [System.Windows.Input.Cursors]::None
                $w.Left = 0
                $w.Top = 0
                $w.Width = 100
                $w.Height = 100
                $w.Show()
                $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($w)).EnsureHandle()
                [Win32KryptexBoundV8]::SetWindowPos($hwnd, [IntPtr](-1), $r.Left, $r.Top, ($r.Right - $r.Left), ($r.Bottom - $r.Top), 0x0040) | Out-Null
                [void]$script:blackOverlayWindows.Add($w)
            } catch {}
        }
    }

    function Close-BlackStandbyFallback {
        foreach ($w in @($script:blackOverlayWindows)) {
            try { $w.Close() } catch {}
        }
        $script:blackOverlayWindows.Clear()
    }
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
            $script:ignoreSessionLockUntilMs = [Win32KryptexBoundV8]::NowMs() + 5000
            $script:isSessionLocked = $true
            try { [Win32KryptexBoundV8]::LockWorkStation() | Out-Null } catch {}
            $script:sleepStage = 2
            $script:sleepStepTimer.Interval = [TimeSpan]::FromMilliseconds(750)
            $script:sleepStepTimer.Start()
        } elseif ($script:sleepStage -eq 2) {
            $script:sleepStage = 0
            [Win32KryptexBoundV8]::TurnScreenOff($script:ourHwnd)
        } elseif ($script:sleepStage -eq 3) {
            $script:sleepStage = 0
            $fallbackRects = [Win32KryptexBoundV8]::EnterDdcStandby()
            $fbCount = if ($fallbackRects) { $fallbackRects.Count } else { 0 }
            Write-Log "DDC/CI Standby active (fallback black-screen monitors: $fbCount)."
            if ($fbCount -gt 0) {
                Show-BlackStandbyFallback $fallbackRects
            }
        }
    })

    $script:reSleepTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:reSleepTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:reSleepTimer.Add_Tick({
        $script:reSleepTimer.Stop()
        $nowMs = [Win32KryptexBoundV8]::NowMs()
        if ($script:isScreenOff -and (-not $script:isSessionLocked) -and (($nowMs - [Win32KryptexBoundV8]::LastKeyPressMs) -gt 1500)) {
            if (($nowMs - $script:lastReSleepWindowStartMs) -gt 30000) {
                $script:reSleepCount = 0
                $script:lastReSleepWindowStartMs = $nowMs
            }
            if ($script:reSleepCount -lt 5) {
                $script:reSleepCount++
                $script:lastReSleepMs = $nowMs
                Write-Log "Display woke without keypress (mouse/background). Putting display back to sleep."
                [Win32KryptexBoundV8]::TurnScreenOff($script:ourHwnd)
            }
        }
    })

    $script:resumeFromSleep = {
        param([string]$reason)
        $script:sleepStepTimer.Stop()
        $script:reSleepTimer.Stop()
        $script:sleepStage = 0
        Write-Log "$reason. Resuming display."
        if ($script:inStandbyMode) {
            $script:inStandbyMode = $false
            Close-BlackStandbyFallback
            [Win32KryptexBoundV8]::ExitDdcStandby()
        }
        $script:isScreenOff = $false
        [Win32KryptexBoundV8]::ForceSleepMode = $false
        [Win32KryptexBoundV8]::NotifyDisplayResuming()
        Exit-MaxPerformanceAsync
        [Win32KryptexBoundV8]::ResetActivity()
        $script:wakeGraceUntilMs = [Win32KryptexBoundV8]::NowMs() + 20000
    }

    $script:requestSleep = {
        param([string]$reason, [bool]$lockWorkstation = $false, [bool]$isForce = $false, [int]$initialDelayMs = 450)
        $script:sleepStepTimer.Stop()
        $script:reSleepTimer.Stop()
        try { [Win32KryptexBoundV8]::ShowWindow($script:ourHwnd, 0) | Out-Null } catch {}

        if ($script:standbyMode) {
            Write-Log "$reason. Entering DDC/CI Standby mode (DPMS sleep disabled)."
            $script:inStandbyMode = $true
            $script:isScreenOff = $true
            [Win32KryptexBoundV8]::ScreenSleeping = $true
            [Win32KryptexBoundV8]::ForceSleepMode = $isForce
            $script:reSleepCount = 0
            [Win32KryptexBoundV8]::BeginSleepInputGuard(600)
            Enter-MaxPerformanceAsync
            $script:sleepStage = 3
            $script:sleepStepTimer.Interval = [TimeSpan]::FromMilliseconds([Math]::Max(50, $initialDelayMs))
            $script:sleepStepTimer.Start()
            return
        }

        Write-Log "$reason. Entering sleep mode (Lock=$lockWorkstation)."
        $script:inStandbyMode = $false
        $script:isScreenOff = $true
        [Win32KryptexBoundV8]::ScreenSleeping = $true
        [Win32KryptexBoundV8]::ForceSleepMode = $isForce
        $script:reSleepCount = 0
        [Win32KryptexBoundV8]::BeginSleepInputGuard(600)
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
            [Win32KryptexBoundV8]::TurnScreenOff($script:ourHwnd)
        }
    }

    $script:sleepNowBtn.Add_Click({
        & $script:requestSleep "User clicked [Sleep Now] (same as Ctrl+Alt+L)" $true $true 450
    })

    $script:helper = New-Object System.Windows.Interop.WindowInteropHelper($script:window)
    $script:ourHwnd = $script:helper.EnsureHandle()
    $script:source = [System.Windows.Interop.HwndSource]::FromHwnd($script:ourHwnd)

    $script:powerNotifyHandle = [Win32KryptexBoundV8]::RegisterInputAndPowerNotifications($script:ourHwnd)
    Write-Log "Raw Input (keyboard-only wake) and display power notifications registered."

    [Win32KryptexBoundV8]::RegisterHotKey($script:ourHwnd, 1, 0x000C, 0x4C) | Out-Null # Win+Shift+L
    [Win32KryptexBoundV8]::RegisterHotKey($script:ourHwnd, 2, 0x0003, 0x4C) | Out-Null # Ctrl+Alt+L
    Write-Log "Hotkeys registered successfully (Win+Shift+L, Ctrl+Alt+L)."

    # Listen for Windows Session Lock / Unlock (Win+L, Start Menu Lock, LockWorkStation)
    $script:sessionSwitchHandler = [Microsoft.Win32.SessionSwitchEventHandler]{
        param($s, $e)
        $nowMs = [Win32KryptexBoundV8]::NowMs()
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
            if ([Win32KryptexBoundV8]::ProcessRawKeyboardInput($lParam, [ref]$vk)) {
                if ($script:isScreenOff -and (-not $script:isSessionLocked)) {
                    & $script:resumeFromSleep "Keyboard press (VK_$vk)"
                }
            }
        } elseif ($msg -eq 0x0218) { # WM_POWERBROADCAST
            $dispState = 1
            if ([Win32KryptexBoundV8]::ProcessPowerBroadcast($wParam, $lParam, [ref]$dispState)) {
                $nowMs = [Win32KryptexBoundV8]::NowMs()
                if ($dispState -eq 0) {
                    if (-not $script:isScreenOff -and (($nowMs - [Win32KryptexBoundV8]::LastKeyPressMs) -gt 3000)) {
                        $script:isScreenOff = $true
                        [Win32KryptexBoundV8]::ScreenSleeping = $true
                        if (Get-Command Update-RemoteStatusSnapshot -ErrorAction SilentlyContinue) {
                            Update-RemoteStatusSnapshot
                        }
                    }
                } elseif ($dispState -eq 1 -and $script:isScreenOff -and (-not $script:isSessionLocked) -and (-not $script:inStandbyMode)) {
                    if ((($nowMs - [Win32KryptexBoundV8]::LastTurnOffMs) -gt 1500) -and (($nowMs - [Win32KryptexBoundV8]::LastKeyPressMs) -gt 1500)) {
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
        try { Close-BlackStandbyFallback } catch {}
        if ($script:inStandbyMode) { try { [Win32KryptexBoundV8]::ExitDdcStandby() } catch {} }
        try { [Win32KryptexBoundV8]::StopRemoteServer() } catch {}
        try { Exit-MaxPerformanceAsync } catch {}
        try { [Microsoft.Win32.SystemEvents]::remove_SessionSwitch($script:sessionSwitchHandler) } catch {}
        if ($script:powerNotifyHandle -ne [IntPtr]::Zero) {
            try { [Win32KryptexBoundV8]::UnregisterPowerSettingNotification($script:powerNotifyHandle) | Out-Null } catch {}
        }
        [Win32KryptexBoundV8]::StopNativeTracker()
        [Win32KryptexBoundV8]::UnregisterHotKey($script:ourHwnd, 1) | Out-Null
        [Win32KryptexBoundV8]::UnregisterHotKey($script:ourHwnd, 2) | Out-Null
        Write-Log "Kryptex Companion Exited."
    })

    # ---- Phone Remote Status & Server Startup ----
    function Get-RemoteNetworkInfo {
        $lanIp = ""
        $tsIp = ""
        try {
            $addrs = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
                $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '192.168.56.*'
            }
            foreach ($a in $addrs) {
                if ($a.InterfaceAlias -eq 'Tailscale' -or $a.IPAddress -match '^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.') {
                    if (-not $tsIp) { $tsIp = $a.IPAddress }
                } elseif (-not $lanIp) {
                    $lanIp = $a.IPAddress
                }
            }
        } catch {}
        return @{ LanIp = $lanIp; TailscaleIp = $tsIp }
    }

    function Update-RemoteStatusSnapshot {
        try {
            $miners = Get-Process -Name $script:minerProcesses -ErrorAction SilentlyContinue
            $minerRunning = [bool]($miners -and $miners.Count -gt 0)
            $idleSec = 0
            try {
                if (-not $script:isScreenOff) {
                    $idleSec = [Win32KryptexBoundV8]::GetIdleSeconds()
                }
            } catch {}
            $obj = @{
                host = $env:COMPUTERNAME
                sleeping = [bool]$script:isScreenOff
                locked = [bool]$script:isSessionLocked
                autoSleepEnabled = [bool]$script:autoSleepEnabled
                timeText = [string]$script:timeInputText
                idleThresholdSeconds = [int]$script:idleThresholdSeconds
                idleSeconds = [int]$idleSec
                minerRunning = $minerRunning
                displayState = [int][Win32KryptexBoundV8]::CurrentDisplayState
                lockOnRemoteSleep = [bool]$script:lockOnRemoteSleep
                standbyMode = [bool]$script:standbyMode
                restarting = [bool]$script:restartPending
            }
            [Win32KryptexBoundV8]::RemoteStatusJson = ($obj | ConvertTo-Json -Compress)
        } catch {}
    }

    if ($script:remoteEnabled) {
        $netInfo = Get-RemoteNetworkInfo
        $tsBase = if ($netInfo.TailscaleIp) { "http://$($netInfo.TailscaleIp):$($script:remotePort)" } else { "" }
        $lanBase = if ($netInfo.LanIp) { "http://$($netInfo.LanIp):$($script:remotePort)" } else { "" }
        $tsUrl = if ($tsBase) { "$tsBase/?token=$($script:remoteToken)" } else { "" }
        $lanUrl = if ($lanBase) { "$lanBase/?token=$($script:remoteToken)" } else { "" }
        $tsToggle = if ($tsBase) { "$tsBase/api/toggle-sleep?token=$($script:remoteToken)" } else { "" }
        $lanToggle = if ($lanBase) { "$lanBase/api/toggle-sleep?token=$($script:remoteToken)" } else { "" }

        [Win32KryptexBoundV8]::PairUrlsJson = (@{
            host = $env:COMPUTERNAME
            tailscaleUrl = $tsUrl
            lanUrl = $lanUrl
            tailscaleToggle = $tsToggle
            lanToggle = $lanToggle
            token = $script:remoteToken
        } | ConvertTo-Json -Compress)

        try {
            $urlsText = @(
                "Kryptex Auto-Sleep Phone Remote URLs ($env:COMPUTERNAME)",
                "Do not share these links (they include your private access token).",
                "",
                "Tailscale (works anywhere):",
                "  Web App:      $tsUrl",
                "  POST Toggle:  $tsToggle",
                "",
                "Home Wi-Fi (LAN):",
                "  Web App:      $lanUrl",
                "  POST Toggle:  $lanToggle",
                "",
                "Desktop Pairing Page (this PC only):",
                "  http://127.0.0.1:$($script:remotePort)/pair"
            ) -join "`r`n"
            Set-Content -Path (Join-Path $script:baseDir "phone-remote-urls.txt") -Value $urlsText -Force
        } catch {}

        Update-RemoteStatusSnapshot
        $uiHtmlPath = Join-Path $script:baseDir "phone-ui.html"
        $started = [Win32KryptexBoundV8]::StartRemoteServer($script:remotePort, $script:remoteToken, $uiHtmlPath)
        if ($started) {
            Write-Log "Phone Remote server listening on port $($script:remotePort) (LAN: $lanBase | Tailscale: $tsBase)."
        } else {
            Write-Log "Phone Remote server failed to start on port $($script:remotePort): $([Win32KryptexBoundV8]::RemoteServerError)"
        }
    }

    # Start dedicated 250 FPS C# window tracker thread
    [Win32KryptexBoundV8]::StartNativeTracker($script:ourHwnd)

    # Idle, DPMS & Phone Remote command dispatcher timer (every 150ms)
    $script:timer = New-Object System.Windows.Threading.DispatcherTimer
    $script:timer.Interval = [TimeSpan]::FromMilliseconds(150)

    $script:lastVideoPlayingLogMs = 0
    $script:lastStatusSyncMs = 0

    $script:timer.Add_Tick({
        try {
            $nowMs = [Win32KryptexBoundV8]::NowMs()

            # Drain any pending phone remote commands on the safe WPF STA thread
            $cmd = $null
            while ([Win32KryptexBoundV8]::RemoteQueue.TryDequeue([ref]$cmd)) {
                try {
                    switch ($cmd.Action) {
                        'toggle-sleep' {
                            $useLock = $script:lockOnRemoteSleep
                            if ($cmd.Param -eq 'true') { $useLock = $true }
                            elseif ($cmd.Param -eq 'false') { $useLock = $false }
                            if ($script:isScreenOff) {
                                $wasStandby = $script:inStandbyMode
                                & $script:resumeFromSleep "Phone remote [Toggle -> Wake]"
                                if (-not $wasStandby) { [Win32KryptexBoundV8]::WakeScreen($script:ourHwnd) }
                            } else {
                                & $script:requestSleep "Phone remote [Toggle -> Sleep]" $useLock $true 150
                            }
                        }
                        'sleep' {
                            if (-not $script:isScreenOff) {
                                $useLock = $script:lockOnRemoteSleep
                                if ($cmd.Param -eq 'true') { $useLock = $true }
                                elseif ($cmd.Param -eq 'false') { $useLock = $false }
                                & $script:requestSleep "Phone remote [Sleep]" $useLock $true 150
                            }
                        }
                        'wake' {
                            if ($script:isScreenOff -or ([Win32KryptexBoundV8]::CurrentDisplayState -ne 1)) {
                                $wasStandby = $script:inStandbyMode
                                & $script:resumeFromSleep "Phone remote [Wake Display]"
                                if (-not $wasStandby) { [Win32KryptexBoundV8]::WakeScreen($script:ourHwnd) }
                            }
                        }
                        'standby-mode' {
                            if ($cmd.Param -eq 'true') { $script:standbyMode = $true }
                            elseif ($cmd.Param -eq 'false') { $script:standbyMode = $false }
                            else { $script:standbyMode = -not $script:standbyMode }
                            Save-Config
                            Write-Log "Phone remote set standbyMode=$($script:standbyMode)."
                        }
                        'restart' {
                            if (-not $script:restartPending) {
                                $script:restartPending = $true
                                Write-Log "Phone remote [Restart PC]. Initiating Windows restart in 3s."
                                try {
                                    Start-Process -FilePath "shutdown.exe" -ArgumentList "/r","/t","3","/c","Kryptex Sleep phone remote restart" -WindowStyle Hidden
                                } catch {
                                    $script:restartPending = $false
                                    Write-Log "Phone remote [Restart PC] failed: $($_.Exception.Message)"
                                }
                            }
                        }
                        'toggle-autosleep' {
                            $script:autoSleepEnabled = -not $script:autoSleepEnabled
                            Update-UIState
                            Save-Config
                            if ($script:autoSleepEnabled) {
                                Write-Log "Phone remote enabled Auto Sleep."
                            } else {
                                Write-Log "Phone remote disabled Auto Sleep."
                            }
                        }
                        'lock-pref' {
                            if ($cmd.Param -eq 'true') { $script:lockOnRemoteSleep = $true }
                            elseif ($cmd.Param -eq 'false') { $script:lockOnRemoteSleep = $false }
                            else { $script:lockOnRemoteSleep = -not $script:lockOnRemoteSleep }
                            Save-Config
                            Write-Log "Phone remote set lockOnRemoteSleep=$($script:lockOnRemoteSleep)."
                        }
                        'timeout' {
                            $parsed = Parse-TimeString $cmd.Param
                            if ($parsed) {
                                $script:idleThresholdSeconds = $parsed.Seconds
                                $script:timeInputText = $parsed.Formatted
                                $script:timeInput.Text = $parsed.Formatted
                                Save-Config
                                Write-Log "Phone remote updated idle timeout to $($parsed.Formatted) ($($parsed.Seconds)s)."
                            }
                        }
                    }
                    Update-RemoteStatusSnapshot
                } catch {
                    Write-Log "REMOTE CMD ERROR ($($cmd.Action)): $($_.Exception.Message)"
                } finally {
                    $cmd.Done.Set()
                }
            }

            if ($script:remoteEnabled -and (($nowMs - $script:lastStatusSyncMs) -ge 1000)) {
                $script:lastStatusSyncMs = $nowMs
                Update-RemoteStatusSnapshot
            }

            if ($script:isScreenOff) {
                # Fallback keyboard-only poll while sleeping (mouse never wakes)
                if (-not $script:isSessionLocked) {
                    $triggerReason = ""
                    if ([Win32KryptexBoundV8]::CheckKeyboardWake([ref]$triggerReason)) {
                        & $script:resumeFromSleep $triggerReason
                    }
                }
                return
            }

            [Win32KryptexBoundV8]::PollAwakeActivity()

            if ($script:autoSleepEnabled -and ($nowMs -gt $script:wakeGraceUntilMs)) {
                if (($nowMs - $script:lastIdleCheckMs) -ge 2000) {
                    $script:lastIdleCheckMs = $nowMs

                    $miners = Get-Process -Name $script:minerProcesses -ErrorAction SilentlyContinue
                    if ($miners) {
                        $idleSec = [Win32KryptexBoundV8]::GetIdleSeconds()

                        if ($idleSec -ge $script:idleThresholdSeconds) {
                            # Verify whether a video (YouTube, browser video/audio) is currently playing
                            $videoStatus = Test-IsVideoOrAudioPlaying
                            if ($videoStatus.IsPlaying) {
                                # Prevent auto-sleep while YouTube/video is playing; reset activity tick so user is not interrupted
                                [Win32KryptexBoundV8]::ResetActivity()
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
