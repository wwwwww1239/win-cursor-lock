// CursorLock - keep the mouse cursor inside one monitor while all monitors stay on.
// Build: see build.cmd (uses the csc.exe that ships with .NET Framework, no SDK needed).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace CursorLock
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct MSLLHOOKSTRUCT
    {
        public POINT pt;
        public int mouseData;
        public int flags;
        public int time;
        public IntPtr dwExtraInfo;
    }

    internal sealed class MonitorInfo
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
        public bool Primary;

        public int Width { get { return Right - Left; } }
        public int Height { get { return Bottom - Top; } }

        public string Label(int index)
        {
            string tag = Primary ? "主屏" : "副屏";
            return string.Format("显示器 {0} · {1}x{2} · {3}", index + 1, Width, Height, tag);
        }
    }

    internal sealed class LockBounds
    {
        public readonly int Left;
        public readonly int Top;
        public readonly int Right;
        public readonly int Bottom;

        public LockBounds(int left, int top, int right, int bottom)
        {
            Left = left;
            Top = top;
            Right = right;
            Bottom = bottom;
        }
    }

    internal static class Native
    {
        public const int WM_HOTKEY = 0x0312;
        public const int WH_MOUSE_LL = 14;
        public const int WM_MOUSEMOVE = 0x0200;

        public delegate bool EnumProc(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data);
        public delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")] private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] public static extern bool ClipCursor(ref RECT r);
        [DllImport("user32.dll")] public static extern bool ClipCursor(IntPtr p);
        [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mod, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc proc, IntPtr data);
        [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFO mi);
        [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);
        [DllImport("user32.dll", SetLastError = true)] public static extern bool UnhookWindowsHookEx(IntPtr hhk);
        [DllImport("user32.dll")] public static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
        [DllImport("kernel32.dll", CharSet = CharSet.Auto)] public static extern IntPtr GetModuleHandle(string name);

        public static void EnableDpiAwareness()
        {
            try
            {
                // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4 (Win10 1703+)
                if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return;
            }
            catch { }
            try { SetProcessDPIAware(); } catch { }
        }

        public static List<MonitorInfo> GetMonitors()
        {
            List<MonitorInfo> result = new List<MonitorInfo>();
            EnumProc cb = delegate(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data)
            {
                MONITORINFO mi = new MONITORINFO();
                mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                MonitorInfo item = new MonitorInfo();
                if (GetMonitorInfo(hMon, ref mi))
                {
                    item.Left = mi.rcMonitor.Left;
                    item.Top = mi.rcMonitor.Top;
                    item.Right = mi.rcMonitor.Right;
                    item.Bottom = mi.rcMonitor.Bottom;
                    item.Primary = (mi.dwFlags & 1u) != 0;
                }
                else
                {
                    item.Left = rc.Left;
                    item.Top = rc.Top;
                    item.Right = rc.Right;
                    item.Bottom = rc.Bottom;
                }
                result.Add(item);
                return true;
            };
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, cb, IntPtr.Zero);
            result.Sort(delegate(MonitorInfo a, MonitorInfo b)
            {
                if (a.Left != b.Left) return a.Left.CompareTo(b.Left);
                return a.Top.CompareTo(b.Top);
            });
            return result;
        }
    }

    internal sealed class HotkeyWindow : NativeWindow
    {
        private readonly App _app;

        public HotkeyWindow(App app)
        {
            _app = app;
            CreateParams cp = new CreateParams();
            cp.Caption = "CursorLockHotkeyWindow";
            cp.X = 0;
            cp.Y = 0;
            cp.Width = 0;
            cp.Height = 0;
            cp.Style = 0;
            cp.ExStyle = 0x80;
            CreateHandle(cp);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_HOTKEY)
            {
                _app.ToggleLock();
            }
            base.WndProc(ref m);
        }
    }

    internal sealed class App : ApplicationContext
    {
        private const int HOTKEY_ID = 0xB10C;
        private const uint MOD_ALT = 0x0001;
        private const uint MOD_CONTROL = 0x0002;
        private const uint VK_L = 0x4C;
        private const string RUN_KEY = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RUN_NAME = "CursorLock";
        private const string SETTINGS_KEY = @"Software\CursorLock";
        private const long MAX_LOG_BYTES = 1024 * 1024;
        private static readonly int[] WALL_OPTIONS = new int[] { 0, 8, 24, 48, 100 };

        private readonly string _logPath = Path.Combine(Application.StartupPath, "CursorLock.log");
        private readonly string _exePath = Application.ExecutablePath;

        private List<MonitorInfo> _monitors;
        private readonly NotifyIcon _tray;
        private ContextMenuStrip _menu;
        private readonly System.Windows.Forms.Timer _uiTimer;
        private readonly HotkeyWindow _hotkeyWnd;
        private readonly Thread _worker;
        private readonly Native.HookProc _hookProc;
        private readonly Mutex _mutex;
        private readonly SynchronizationContext _uiSync;

        private ToolStripMenuItem _miStatus;
        private ToolStripMenuItem _miToggle;
        private ToolStripMenuItem _miStrict;
        private ToolStripMenuItem _miScreen;
        private ToolStripMenuItem _miWall;
        private ToolStripMenuItem _miAuto;

        private int _monitorIndex;
        private int _wallThick = 8;
        private volatile LockBounds _bounds = new LockBounds(0, 0, 0, 0);

        public volatile bool Locked = true;
        public volatile bool Strict = false;
        public volatile bool Dirty = true;

        private bool _wasLocked = true;
        private IntPtr _hookId = IntPtr.Zero;
        private int _escapeCount;
        private int _lastEscapeX;
        private int _lastEscapeY;
        private int _lastEscapeFlags;
        private int _loggedEscape;
        private DateTime _lastEscapeLog = DateTime.MinValue;
        private volatile bool _exiting;

        public bool HookOk { get; private set; }
        public int HookError { get; private set; }
        public bool HotkeyOk { get; private set; }
        public bool Elevated { get; private set; }
        public bool Virtualized { get; private set; }
        public int EscapeCount { get { return _escapeCount; } }
        public int LastEscapeX { get { return _lastEscapeX; } }
        public int LastEscapeY { get { return _lastEscapeY; } }
        public int LastEscapeFlags { get { return _lastEscapeFlags; } }

        public App(Mutex mutex)
        {
            _mutex = mutex;
            Elevated = IsElevated();
            RotateLogIfNeeded();
            Log("--- CursorLock " + Application.ProductVersion + " 启动 ---");
            Log("管理员=" + Elevated);

            _monitors = Native.GetMonitors();
            Log("显示器数量=" + _monitors.Count);
            for (int i = 0; i < _monitors.Count; i++)
            {
                MonitorInfo m = _monitors[i];
                Log(string.Format("  屏{0} [{1},{2}]-[{3},{4}] 主屏={5}", i + 1, m.Left, m.Top, m.Right, m.Bottom, m.Primary));
            }
            if (_monitors.Count == 0)
            {
                throw new InvalidOperationException("没有检测到显示器");
            }

            _monitorIndex = FindPrimaryIndex(_monitors);
            LoadSettings();

            Virtualized = IsVirtualized();
            Log("坐标虚拟化=" + Virtualized);
            if (Virtualized) Strict = false;

            BuildMenu();
            _uiSync = SynchronizationContext.Current;
            SystemEvents.DisplaySettingsChanged += OnDisplaySettingsChanged;

            _tray = new NotifyIcon();
            try
            {
                _tray.Icon = new Icon(Path.Combine(Application.StartupPath, "icon.ico"),
                                      SystemInformation.SmallIconSize);
            }
            catch
            {
                _tray.Icon = SystemIcons.Application;
            }
            _tray.Text = "鼠标锁定";
            _tray.ContextMenuStrip = _menu;
            _tray.DoubleClick += delegate { ToggleLock(); };
            _tray.Visible = true;

            ApplyMonitor();

            _hotkeyWnd = new HotkeyWindow(this);
            HotkeyOk = Native.RegisterHotKey(_hotkeyWnd.Handle, HOTKEY_ID, MOD_ALT | MOD_CONTROL, VK_L);
            Log("全局热键=" + HotkeyOk);

            _hookProc = new Native.HookProc(HookCallback);
            IntPtr hMod = Native.GetModuleHandle("user32.dll");
            _hookId = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, _hookProc, hMod, 0);
            HookOk = _hookId != IntPtr.Zero;
            if (!HookOk) HookError = Marshal.GetLastWin32Error();
            Log("鼠标钩子=" + HookOk + " 错误码=" + HookError);

            _worker = new Thread(WorkerLoop);
            _worker.IsBackground = true;
            _worker.Start();

            _uiTimer = new System.Windows.Forms.Timer();
            _uiTimer.Interval = 500;
            _uiTimer.Tick += delegate { UpdateStatus(); };
            _uiTimer.Start();

            UpdateStatus();
            _tray.ShowBalloonTip(4000, "CursorLock 已运行",
                HookOk ? "鼠标已锁定。按 Ctrl+Alt+L 暂停/恢复。" : "鼠标钩子安装失败，仅用系统裁剪。",
                ToolTipIcon.Info);
        }

        private void BuildMenu()
        {
            _menu = new ContextMenuStrip();

            _miStatus = new ToolStripMenuItem();
            _miStatus.Enabled = false;

            _miToggle = new ToolStripMenuItem("启用锁定 (Ctrl+Alt+L)");
            _miToggle.Click += delegate
            {
                Locked = !Locked;
                Log("手动切换 启用=" + Locked);
                UpdateStatus();
            };

            _miStrict = new ToolStripMenuItem("坐标回弹（兜底，默认关闭）");
            _miStrict.Checked = Strict;
            _miStrict.Click += delegate
            {
                Strict = !Strict;
                _miStrict.Checked = Strict;
                SaveSettings();
                Log("坐标回弹=" + Strict);
            };

            _miScreen = new ToolStripMenuItem("锁定到");
            RebuildScreenMenu();

            _miWall = new ToolStripMenuItem("墙厚（离边界留多少像素）");
            foreach (int n in WALL_OPTIONS)
            {
                int value = n;
                ToolStripMenuItem item = new ToolStripMenuItem(n == 0 ? "0（贴着边界）" : n + " 像素");
                item.Checked = (n == _wallThick);
                item.Click += delegate
                {
                    _wallThick = value;
                    ApplyMonitor();
                    RefreshWallChecks();
                    SaveSettings();
                    UpdateStatus();
                };
                _miWall.DropDownItems.Add(item);
            }

            _miAuto = new ToolStripMenuItem("开机自动启动");
            _miAuto.Checked = IsAutoStart();
            _miAuto.Click += delegate
            {
                SetAutoStart(!IsAutoStart());
                _miAuto.Checked = IsAutoStart();
            };

            ToolStripMenuItem miDiag = new ToolStripMenuItem("诊断信息…");
            miDiag.Click += delegate { ShowDiagnostics(); };

            ToolStripMenuItem miLog = new ToolStripMenuItem("打开日志");
            miLog.Click += delegate
            {
                try { System.Diagnostics.Process.Start("notepad.exe", "\"" + _logPath + "\""); }
                catch { }
            };

            ToolStripMenuItem miExit = new ToolStripMenuItem("退出");
            miExit.Click += delegate { ExitApp(); };

            _menu.Items.AddRange(new ToolStripItem[]
            {
                _miStatus,
                new ToolStripSeparator(),
                _miToggle,
                _miStrict,
                _miScreen,
                _miWall,
                _miAuto,
                new ToolStripSeparator(),
                miDiag,
                miLog,
                miExit
            });
        }

        private void RebuildScreenMenu()
        {
            _miScreen.DropDownItems.Clear();
            for (int i = 0; i < _monitors.Count; i++)
            {
                int index = i;
                ToolStripMenuItem item = new ToolStripMenuItem(_monitors[i].Label(i));
                item.Checked = (i == _monitorIndex);
                item.Click += delegate
                {
                    _monitorIndex = index;
                    ApplyMonitor();
                    RefreshScreenChecks();
                    SaveSettings();
                    UpdateStatus();
                };
                _miScreen.DropDownItems.Add(item);
            }
        }

        private void RefreshScreenChecks()
        {
            for (int i = 0; i < _miScreen.DropDownItems.Count; i++)
            {
                ToolStripMenuItem item = _miScreen.DropDownItems[i] as ToolStripMenuItem;
                if (item != null) item.Checked = (i == _monitorIndex);
            }
        }

        private void RefreshWallChecks()
        {
            for (int i = 0; i < _miWall.DropDownItems.Count && i < WALL_OPTIONS.Length; i++)
            {
                ToolStripMenuItem item = _miWall.DropDownItems[i] as ToolStripMenuItem;
                if (item != null) item.Checked = (WALL_OPTIONS[i] == _wallThick);
            }
        }

        private static int FindPrimaryIndex(List<MonitorInfo> monitors)
        {
            for (int i = 0; i < monitors.Count; i++)
            {
                if (monitors[i].Primary) return i;
            }
            return 0;
        }

        private void OnDisplaySettingsChanged(object sender, EventArgs e)
        {
            if (_exiting) return;
            if (_uiSync != null)
            {
                _uiSync.Post(delegate
                {
                    if (!_exiting) RefreshMonitors();
                }, null);
            }
        }

        private void RefreshMonitors()
        {
            MonitorInfo prev = (_monitorIndex >= 0 && _monitorIndex < _monitors.Count) ? _monitors[_monitorIndex] : null;
            List<MonitorInfo> updated = Native.GetMonitors();
            if (updated.Count == 0) return;

            int nextIndex = FindPrimaryIndex(updated);
            if (prev != null && !prev.Primary)
            {
                int matched = -1;
                for (int i = 0; i < updated.Count; i++)
                {
                    MonitorInfo m = updated[i];
                    if (m.Left == prev.Left && m.Top == prev.Top && m.Right == prev.Right && m.Bottom == prev.Bottom)
                    {
                        matched = i;
                        break;
                    }
                }
                if (matched >= 0) nextIndex = matched;
                else if (_monitorIndex >= 0 && _monitorIndex < updated.Count) nextIndex = _monitorIndex;
            }

            _monitors = updated;
            _monitorIndex = nextIndex;
            Virtualized = IsVirtualized();
            if (Virtualized)
            {
                Strict = false;
                _miStrict.Checked = false;
            }

            Log("显示器布局变更，数量=" + _monitors.Count);
            for (int i = 0; i < _monitors.Count; i++)
            {
                MonitorInfo m = _monitors[i];
                Log(string.Format("  屏{0} [{1},{2}]-[{3},{4}] 主屏={5}", i + 1, m.Left, m.Top, m.Right, m.Bottom, m.Primary));
            }

            RebuildScreenMenu();
            ApplyMonitor();
            UpdateStatus();
        }

        private void ApplyMonitor()
        {
            MonitorInfo m = _monitors[_monitorIndex];
            int l = m.Left;
            int t = m.Top;
            int r = m.Right;
            int b = m.Bottom;

            if (_wallThick > 0)
            {
                bool padL = false;
                bool padR = false;
                bool padT = false;
                bool padB = false;

                for (int j = 0; j < _monitors.Count; j++)
                {
                    if (j == _monitorIndex) continue;
                    MonitorInfo o = _monitors[j];
                    bool vOverlap = (o.Top < m.Bottom) && (o.Bottom > m.Top);
                    bool hOverlap = (o.Left < m.Right) && (o.Right > m.Left);
                    if (vOverlap)
                    {
                        if (o.Right <= m.Left) padL = true;
                        else if (o.Left >= m.Right) padR = true;
                    }
                    if (hOverlap)
                    {
                        if (o.Bottom <= m.Top) padT = true;
                        else if (o.Top >= m.Bottom) padB = true;
                    }
                }

                if (padL) l += _wallThick;
                if (padR) r -= _wallThick;
                if (padT) t += _wallThick;
                if (padB) b -= _wallThick;
            }

            _bounds = new LockBounds(l, t, r, b);
            Dirty = true;
            Log(string.Format("锁定区域 [{0},{1}]-[{2},{3}] 墙厚={4}", l, t, r, b, _wallThick));
        }

        private void UpdateStatus()
        {
            string state = Locked ? "已锁定" : "已暂停";
            _miToggle.Checked = Locked;
            _miStatus.Text = state + " · " + _monitors[_monitorIndex].Label(_monitorIndex);
            string tip = "鼠标锁定：" + state;
            if (tip.Length > 60) tip = tip.Substring(0, 60);
            _tray.Text = tip;

            if (_escapeCount != _loggedEscape)
            {
                _loggedEscape = _escapeCount;
                if ((DateTime.Now - _lastEscapeLog).TotalSeconds >= 5)
                {
                    _lastEscapeLog = DateTime.Now;
                    string src = "真实鼠标";
                    if (_lastEscapeFlags == -1) src = "其他程序直接搬光标(SetCursorPos)";
                    else if (_lastEscapeFlags > 0) src = "注入事件(" + _lastEscapeFlags + ")";
                    Log(string.Format("越界 #{0} 位置 {1},{2} 来源={3}", _escapeCount, _lastEscapeX, _lastEscapeY, src));
                }
            }
        }

        public void ToggleLock()
        {
            Locked = !Locked;
            UpdateStatus();
        }

        private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                try
                {
                    if (Locked && (int)wParam == Native.WM_MOUSEMOVE)
                    {
                        LockBounds bounds = _bounds;
                        int l = bounds.Left;
                        int t = bounds.Top;
                        int r = bounds.Right;
                        int b = bounds.Bottom;
                        if (r - l > 1 && b - t > 1)
                        {
                            MSLLHOOKSTRUCT s = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
                            int x = s.pt.X;
                            int y = s.pt.Y;
                            int cx = x;
                            int cy = y;
                            if (cx < l) cx = l;
                            if (cx > r - 1) cx = r - 1;
                            if (cy < t) cy = t;
                            if (cy > b - 1) cy = b - 1;
                            if (cx != x || cy != y)
                            {
                                _escapeCount++;
                                _lastEscapeX = x;
                                _lastEscapeY = y;
                                _lastEscapeFlags = s.flags;
                                Native.SetCursorPos(cx, cy);
                                return (IntPtr)1;
                            }
                        }
                    }
                }
                catch { }
            }
            return Native.CallNextHookEx(_hookId, nCode, wParam, lParam);
        }

        private void WorkerLoop()
        {
            int tick = 0;
            while (!_exiting)
            {
                try
                {
                    if (!Locked)
                    {
                        if (_wasLocked)
                        {
                            Native.ClipCursor(IntPtr.Zero);
                            _wasLocked = false;
                        }
                    }
                    else
                    {
                        if (!_wasLocked)
                        {
                            _wasLocked = true;
                            Dirty = true;
                            EnsureCursorInside();
                        }
                        if (Dirty || (tick % 4) == 0)
                        {
                            ApplyClip();
                            Dirty = false;
                        }
                        if (Strict) ClampCursor();
                    }
                }
                catch { }
                Thread.Sleep(16);
                tick = (tick + 1) % 1000;
            }
        }

        private void ApplyClip()
        {
            LockBounds b = _bounds;
            if ((b.Right - b.Left) < 2 || (b.Bottom - b.Top) < 2) return;
            RECT r;
            r.Left = b.Left;
            r.Top = b.Top;
            r.Right = b.Right;
            r.Bottom = b.Bottom;
            Native.ClipCursor(ref r);
        }

        private void ClampCursor()
        {
            POINT p;
            if (!Native.GetCursorPos(out p)) return;
            LockBounds b = _bounds;
            if ((b.Right - b.Left) < 2 || (b.Bottom - b.Top) < 2) return;
            int x = p.X;
            int y = p.Y;
            int cx = x;
            int cy = y;
            if (cx < b.Left) cx = b.Left;
            if (cx > b.Right - 1) cx = b.Right - 1;
            if (cy < b.Top) cy = b.Top;
            if (cy > b.Bottom - 1) cy = b.Bottom - 1;
            if (cx != x || cy != y)
            {
                _escapeCount++;
                _lastEscapeX = x;
                _lastEscapeY = y;
                _lastEscapeFlags = -1;
                Native.SetCursorPos(cx, cy);
            }
        }

        private void EnsureCursorInside()
        {
            POINT p;
            if (!Native.GetCursorPos(out p)) return;
            LockBounds b = _bounds;
            if (p.X < b.Left || p.X > b.Right - 1 || p.Y < b.Top || p.Y > b.Bottom - 1)
            {
                Native.SetCursorPos((b.Left + b.Right) / 2, (b.Top + b.Bottom) / 2);
            }
        }

        private bool IsVirtualized()
        {
            int w = 0;
            for (int i = 0; i < _monitors.Count; i++)
            {
                if (_monitors[i].Primary) { w = _monitors[i].Width; break; }
            }
            if (w <= 0) return false;
            return Native.GetSystemMetrics(0) != w;
        }

        private static bool IsElevated()
        {
            try
            {
                System.Security.Principal.WindowsIdentity id =
                    System.Security.Principal.WindowsIdentity.GetCurrent();
                System.Security.Principal.WindowsPrincipal p =
                    new System.Security.Principal.WindowsPrincipal(id);
                return p.IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
            }
            catch { return false; }
        }

        private static bool IsAutoStart()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RUN_KEY, false))
                {
                    return k != null && k.GetValue(RUN_NAME) != null;
                }
            }
            catch { return false; }
        }

        private void SetAutoStart(bool on)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RUN_KEY, true))
                {
                    if (k == null) return;
                    if (on) k.SetValue(RUN_NAME, "\"" + _exePath + "\"");
                    else k.DeleteValue(RUN_NAME, false);
                }
            }
            catch (Exception ex)
            {
                Log("设置开机自启失败: " + ex.Message);
            }
        }

        private void LoadSettings()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(SETTINGS_KEY, false))
                {
                    if (k == null) return;
                    object strictVal = k.GetValue("Strict");
                    if (strictVal is int) Strict = ((int)strictVal) != 0;

                    object wallVal = k.GetValue("WallThick");
                    if (wallVal is int)
                    {
                        int w = (int)wallVal;
                        for (int i = 0; i < WALL_OPTIONS.Length; i++)
                        {
                            if (WALL_OPTIONS[i] == w) { _wallThick = w; break; }
                        }
                    }

                    object monVal = k.GetValue("MonitorIndex");
                    if (monVal is int)
                    {
                        int idx = (int)monVal;
                        if (idx >= 0 && idx < _monitors.Count) _monitorIndex = idx;
                    }
                }
            }
            catch { }
        }

        private void SaveSettings()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(SETTINGS_KEY))
                {
                    if (k == null) return;
                    k.SetValue("Strict", Strict ? 1 : 0, RegistryValueKind.DWord);
                    k.SetValue("WallThick", _wallThick, RegistryValueKind.DWord);
                    k.SetValue("MonitorIndex", _monitorIndex, RegistryValueKind.DWord);
                }
            }
            catch { }
        }

        private void ShowDiagnostics()
        {
            string src = "（无）";
            if (_lastEscapeFlags == -1) src = "别的程序直接搬光标（不是鼠标事件）";
            else if (_lastEscapeFlags == 0) src = "真实鼠标";
            else if (_lastEscapeFlags > 0) src = "注入的鼠标事件（flags=" + _lastEscapeFlags + "）";

            LockBounds b = _bounds;
            string text =
                "CursorLock " + Application.ProductVersion + Environment.NewLine +
                "管理员权限：" + Elevated + Environment.NewLine +
                "鼠标钩子：" + HookOk + "（错误码 " + HookError + "）" + Environment.NewLine +
                "热键 Ctrl+Alt+L：" + HotkeyOk + Environment.NewLine +
                "坐标回弹：" + Strict + Environment.NewLine +
                "墙厚：" + _wallThick + " px" + Environment.NewLine +
                "坐标虚拟化：" + Virtualized + Environment.NewLine +
                "当前锁定：" + Locked + Environment.NewLine +
                "越界次数：" + _escapeCount + Environment.NewLine +
                "最近一次越界：" + _lastEscapeX + "," + _lastEscapeY + " 来源=" + src + Environment.NewLine +
                "锁定区域：[" + b.Left + "," + b.Top + "]-[" + b.Right + "," + b.Bottom + "]" + Environment.NewLine +
                Environment.NewLine + "日志：" + _logPath;

            MessageBox.Show(text, "CursorLock 诊断", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        public void ExitApp()
        {
            _exiting = true;
            Log("手动退出");
            Locked = false;
            try { SystemEvents.DisplaySettingsChanged -= OnDisplaySettingsChanged; } catch { }
            try { Native.ClipCursor(IntPtr.Zero); } catch { }
            if (_hookId != IntPtr.Zero)
            {
                try { Native.UnhookWindowsHookEx(_hookId); } catch { }
                _hookId = IntPtr.Zero;
            }
            try { Native.UnregisterHotKey(_hotkeyWnd.Handle, HOTKEY_ID); } catch { }
            try { _hotkeyWnd.DestroyHandle(); } catch { }

            _uiTimer.Stop();
            _tray.Visible = false;
            _tray.Dispose();
            Log("--- 已退出 ---");
            try { _mutex.ReleaseMutex(); } catch { }
            ExitThread();
        }

        private void RotateLogIfNeeded()
        {
            try
            {
                if (File.Exists(_logPath) && new FileInfo(_logPath).Length > MAX_LOG_BYTES)
                {
                    string oldPath = _logPath + ".old";
                    if (File.Exists(oldPath)) File.Delete(oldPath);
                    File.Move(_logPath, oldPath);
                }
            }
            catch { }
        }

        private void Log(string message)
        {
            try
            {
                File.AppendAllText(_logPath,
                    string.Format("{0:yyyy-MM-dd HH:mm:ss}  {1}{2}", DateTime.Now, message, Environment.NewLine));
            }
            catch { }
        }
    }

    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            bool createdNew;
            Mutex mutex = new Mutex(false, "Local\\CursorLockTrayApp", out createdNew);
            if (!createdNew)
            {
                MessageBox.Show(
                    "CursorLock 已经在运行了（看右下角托盘图标）。\r\n\r\n如果现在跑的是普通权限版本、而你要锁的是管理员权限的程序，请先在托盘右键「退出」，再用管理员身份启动。",
                    "CursorLock", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            try
            {
                Native.EnableDpiAwareness();
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new App(mutex));
            }
            catch (Exception ex)
            {
                MessageBox.Show("CursorLock 启动失败：\r\n\r\n" + ex.Message,
                    "CursorLock", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally
            {
                try { mutex.ReleaseMutex(); } catch { }
            }
        }
    }
}
