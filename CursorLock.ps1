# CursorLock v2 —— 把鼠标锁在一块屏幕上
# 三层防线：
#   1) 低级鼠标钩子 WH_MOUSE_LL：在系统处理之前改写坐标，光标物理上到不了边界（核心，无空窗）
#   2) ClipCursor：系统级裁剪，每 200ms 重申一次，防止被前台程序重置
#   3) 坐标回弹：15ms 兜底，对付自己用 SetCursorPos 乱跳的程序 / 远程桌面 / 虚拟机
# 不用 DisplayFusion 那套定时纠正，所以快速甩鼠标也越不过去。

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:baseDir = Split-Path -Parent $PSCommandPath
$script:logPath = Join-Path $script:baseDir 'CursorLock.log'

function Write-Log {
    param([string]$Message)
    try {
        $line = ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message)
        Add-Content -LiteralPath $script:logPath -Value $line -ErrorAction SilentlyContinue
    }
    catch { }
}

trap {
    $msg = $_.Exception.Message
    Write-Log "致命错误: $msg"
    try {
        [void][System.Windows.Forms.MessageBox]::Show("CursorLock 启动失败：`r`n`r`n$msg`r`n`r`n日志：$script:logPath", 'CursorLock', 'OK', 'Error')
    }
    catch { }
    exit 1
}

$cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace CL
{
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT
    {
        public POINT pt;
        public int mouseData;
        public int flags;
        public int time;
        public IntPtr dwExtraInfo;
    }

    public class MonitorItem
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
        public bool Primary;
        public int Width { get { return Right - Left; } }
        public int Height { get { return Bottom - Top; } }
    }

    public class HotkeyWindow : NativeWindow
    {
        public void CreateHidden(CreateParams cp)
        {
            CreateHandle(cp);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312)
            {
                Core.ToggleFromHotkey();
            }
            base.WndProc(ref m);
        }
    }

    public static class Core
    {
        private const int HOTKEY_ID = 0xB10C;
        private const uint MOD_ALT = 0x0001;
        private const uint MOD_CONTROL = 0x0002;
        private const uint VK_L = 0x4C;

        private const int WH_MOUSE_LL = 14;
        private const int WM_MOUSEMOVE = 0x0200;

        private delegate bool EnumProc(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data);
        private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")] private static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] private static extern bool ClipCursor(ref RECT r);
        [DllImport("user32.dll")] private static extern bool ClipCursor(IntPtr p);
        [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mod, uint vk);
        [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc proc, IntPtr data);
        [DllImport("user32.dll")] private static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFO mi);
        [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);
        [DllImport("user32.dll", SetLastError = true)] private static extern bool UnhookWindowsHookEx(IntPtr hhk);
        [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
        [DllImport("kernel32.dll", CharSet = CharSet.Auto)] private static extern IntPtr GetModuleHandle(string lpModuleName);
        [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentThread();
        [DllImport("kernel32.dll")] private static extern bool SetThreadPriority(IntPtr hThread, int nPriority);
        [DllImport("winmm.dll")] private static extern uint timeBeginPeriod(uint uPeriod);
        [DllImport("winmm.dll")] private static extern uint timeEndPeriod(uint uPeriod);

        public static volatile bool Enabled = true;
        public static volatile bool Strict = true;
        public static bool HotkeyOk = false;
        public static bool HookOk = false;
        public static int HookError = 0;
        public static int ClampCount = 0;

        // 越界取证：区分是谁在动光标
        //   LastEscapeFlags >= 0 : 鼠标事件（bit0=注入，bit1=低完整性注入）
        //   LastEscapeFlags == -1: 不是鼠标事件，是别的程序直接调 SetCursorPos 搬的
        public static int EscapeCount = 0;
        public static int LastEscapeX = 0;
        public static int LastEscapeY = 0;
        public static int LastEscapeFlags = 0;

        private static int _left = 0;
        private static int _top = 0;
        private static int _right = 0;
        private static int _bottom = 0;
        private static volatile bool _dirty = true;
        private static bool _wasEnabled = true;
        private static HotkeyWindow _wnd = null;
        private static Thread _worker = null;
        private static HookProc _hookProc = null;
        private static IntPtr _hookId = IntPtr.Zero;

        public static bool IsElevated()
        {
            try
            {
                System.Security.Principal.WindowsIdentity id = System.Security.Principal.WindowsIdentity.GetCurrent();
                System.Security.Principal.WindowsPrincipal p = new System.Security.Principal.WindowsPrincipal(id);
                return p.IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
            }
            catch { return false; }
        }

        public static bool MakeDpiAware()
        {
            try { return SetProcessDPIAware(); }
            catch { return false; }
        }

        public static List<MonitorItem> GetMonitors()
        {
            List<MonitorItem> result = new List<MonitorItem>();
            EnumProc cb = delegate(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data)
            {
                MONITORINFO mi = new MONITORINFO();
                mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                MonitorItem item = new MonitorItem();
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
            result.Sort(delegate(MonitorItem a, MonitorItem b)
            {
                if (a.Left != b.Left) return a.Left.CompareTo(b.Left);
                return a.Top.CompareTo(b.Top);
            });
            return result;
        }

        public static bool IsVirtualized()
        {
            List<MonitorItem> ms = GetMonitors();
            int w = 0;
            for (int i = 0; i < ms.Count; i++)
            {
                if (ms[i].Primary) { w = ms[i].Width; break; }
            }
            if (w <= 0) return false;
            return GetSystemMetrics(0) != w;
        }

        public static void SetBounds(int left, int top, int right, int bottom)
        {
            _left = left;
            _top = top;
            _right = right;
            _bottom = bottom;
            _dirty = true;
        }

        public static void SetEnabled(bool on)
        {
            Enabled = on;
        }

        public static void ToggleFromHotkey()
        {
            Enabled = !Enabled;
        }

        private static IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
        {
            if (nCode >= 0)
            {
                try
                {
                    if (Enabled && (int)wParam == WM_MOUSEMOVE)
                    {
                        int l = _left;
                        int t = _top;
                        int r = _right;
                        int b = _bottom;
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
                                EscapeCount++;
                                LastEscapeX = x;
                                LastEscapeY = y;
                                LastEscapeFlags = s.flags;
                                // 吞掉这个越界事件，再把光标钉在墙上。
                                // 只改坐标不吞事件时，后面还有环节会把它算回去，一帧就跑到界外；
                                // 吞掉之后系统根本收不到这次移动。
                                SetCursorPos(cx, cy);
                                return (IntPtr)1;
                            }
                        }
                    }
                }
                catch { }
            }
            return CallNextHookEx(_hookId, nCode, wParam, lParam);
        }

        public static bool Start()
        {
            bool ok = false;
            try
            {
                _wnd = new HotkeyWindow();
                CreateParams cp = new CreateParams();
                cp.Caption = "CursorLockHotkeyWindow";
                cp.X = 0;
                cp.Y = 0;
                cp.Width = 0;
                cp.Height = 0;
                cp.Style = 0;
                cp.ExStyle = 0x80;
                _wnd.CreateHidden(cp);
                ok = RegisterHotKey(_wnd.Handle, HOTKEY_ID, MOD_ALT | MOD_CONTROL, VK_L);
            }
            catch
            {
                ok = false;
            }
            HotkeyOk = ok;

            try
            {
                _hookProc = new HookProc(HookCallback);
                IntPtr hMod = GetModuleHandle("user32.dll");
                _hookId = SetWindowsHookEx(WH_MOUSE_LL, _hookProc, hMod, 0);
                HookOk = _hookId != IntPtr.Zero;
                if (!HookOk)
                {
                    HookError = Marshal.GetLastWin32Error();
                }
            }
            catch
            {
                HookOk = false;
            }

            _worker = new Thread(new ThreadStart(WorkerLoop));
            _worker.IsBackground = true;
            _worker.Start();
            return HookOk;
        }

        private static void WorkerLoop()
        {
            try { timeBeginPeriod(1); } catch { }
            try { SetThreadPriority(GetCurrentThread(), 15); } catch { }

            int tick = 0;
            while (true)
            {
                try
                {
                    if (!Enabled)
                    {
                        if (_wasEnabled)
                        {
                            Release();
                            _wasEnabled = false;
                        }
                    }
                    else
                    {
                        if (!_wasEnabled)
                        {
                            _wasEnabled = true;
                            _dirty = true;
                            EnsureCursorInside();
                        }
                        // 裁剪框每 4ms 补一次：前台游戏抢焦点、串流软件抓鼠标时都会重置它
                        if (_dirty || (tick % 4) == 0)
                        {
                            ApplyClip();
                            _dirty = false;
                        }
                        // 坐标回弹 1ms 一次，甩得再快也追得上
                        if (Strict)
                        {
                            ClampCursor();
                        }
                    }
                }
                catch
                {
                }
                Thread.Sleep(1);
                tick = (tick + 1) % 1000;
            }
        }

        private static void ApplyClip()
        {
            if ((_right - _left) < 2 || (_bottom - _top) < 2) return;
            RECT r;
            r.Left = _left;
            r.Top = _top;
            r.Right = _right;
            r.Bottom = _bottom;
            ClipCursor(ref r);
        }

        private static void Release()
        {
            try { ClipCursor(IntPtr.Zero); } catch { }
        }

        private static void ClampCursor()
        {
            POINT p;
            if (!GetCursorPos(out p)) return;
            int x = p.X;
            int y = p.Y;
            int cx = x;
            int cy = y;
            if (cx < _left) cx = _left;
            if (cx > _right - 1) cx = _right - 1;
            if (cy < _top) cy = _top;
            if (cy > _bottom - 1) cy = _bottom - 1;
            if (cx != x || cy != y)
            {
                // 钩子没看到这次移动，说明是别的程序直接搬的（SetCursorPos / 驱动注入）
                EscapeCount++;
                LastEscapeX = x;
                LastEscapeY = y;
                LastEscapeFlags = -1;
                SetCursorPos(cx, cy);
            }
        }

        private static void EnsureCursorInside()
        {
            POINT p;
            if (!GetCursorPos(out p)) return;
            if (p.X < _left || p.X > _right - 1 || p.Y < _top || p.Y > _bottom - 1)
            {
                SetCursorPos((_left + _right) / 2, (_top + _bottom) / 2);
            }
        }

        public static void Shutdown()
        {
            Enabled = false;
            Release();
            if (_hookId != IntPtr.Zero)
            {
                try { UnhookWindowsHookEx(_hookId); } catch { }
                _hookId = IntPtr.Zero;
            }
            if (_wnd != null)
            {
                try
                {
                    UnregisterHotKey(_wnd.Handle, HOTKEY_ID);
                    _wnd.DestroyHandle();
                }
                catch { }
                _wnd = null;
            }
        }
    }
}
'@

if (-not ('CL.Core' -as [type])) {
    Add-Type -TypeDefinition $cs -Language CSharp -ReferencedAssemblies @('System.dll', 'System.Windows.Forms.dll', 'System.Drawing.dll')
}

Write-Log '--- CursorLock v2 启动 ---'
Write-Log ('进程 PID=' + $PID + '  管理员=' + [CL.Core]::IsElevated())

$script:mutex = New-Object System.Threading.Mutex($false, 'Local\CursorLockTrayApp')
if (-not $script:mutex.WaitOne(0)) {
    Write-Log '已有实例在运行，本次退出'
    try {
        [void][System.Windows.Forms.MessageBox]::Show(
            "CursorLock 已经在运行了（看右下角托盘图标）。`r`n`r`n如果现在跑的是普通权限版本、而你要锁的是管理员权限的程序，请先在托盘右键「退出」，再用管理员版本启动。",
            'CursorLock', 'OK', 'Information')
    }
    catch { }
    exit
}

[void][CL.Core]::MakeDpiAware()
$script:virtualized = [CL.Core]::IsVirtualized()
Write-Log ('坐标虚拟化=' + $script:virtualized)

$script:monitors = @([CL.Core]::GetMonitors())
Write-Log ('显示器数量=' + $script:monitors.Count)
for ($i = 0; $i -lt $script:monitors.Count; $i++) {
    $mm = $script:monitors[$i]
    Write-Log ("  屏{0} [{1},{2}]-[{3},{4}] 主屏={5}" -f ($i + 1), $mm.Left, $mm.Top, $mm.Right, $mm.Bottom, $mm.Primary)
}
if ($script:monitors.Count -eq 0) {
    Write-Log '没有检测到显示器，退出'
    exit
}

$script:monIndex = 0
for ($i = 0; $i -lt $script:monitors.Count; $i++) {
    if ($script:monitors[$i].Primary) { $script:monIndex = $i; break }
}

# 坐标被系统虚拟化时（极少见），坐标回弹会算错位置，改由钩子 + ClipCursor 负责
if ($script:virtualized) {
    [CL.Core]::Strict = $false
    Write-Log '关闭坐标回弹（坐标被虚拟化）'
}

function Get-MonitorLabel {
    param([int]$Index)
    $mm = $script:monitors[$Index]
    $tag = '副屏'
    if ($mm.Primary) { $tag = '主屏' }
    return ('显示器 {0} · {1}x{2} · {3}' -f ($Index + 1), $mm.Width, $mm.Height, $tag)
}

# 墙厚：光标停在离边界还有多少像素的地方。Windows 里两块屏之间的空白区是能穿过去的，
# 所以"摆开留空"没用，只能把墙推进屏幕内部。
$script:wallThick = 8

function Get-WallRect {
    param([int]$Index, [int]$Thick)
    $mm = $script:monitors[$Index]
    $wl = $mm.Left
    $wt = $mm.Top
    $wr = $mm.Right
    $wb = $mm.Bottom
    if ($Thick -le 0) {
        return @{ Left = $wl; Top = $wt; Right = $wr; Bottom = $wb }
    }
    for ($j = 0; $j -lt $script:monitors.Count; $j++) {
        if ($j -eq $Index) { continue }
        $o = $script:monitors[$j]
        $vOverlap = ($o.Top -lt $wb) -and ($o.Bottom -gt $wt)
        $hOverlap = ($o.Left -lt $wr) -and ($o.Right -gt $wl)
        if ($vOverlap) {
            if ($o.Right -le $wl) { $wl = $wl + $Thick }
            elseif ($o.Left -ge $wr) { $wr = $wr - $Thick }
        }
        if ($hOverlap) {
            if ($o.Bottom -le $wt) { $wt = $wt + $Thick }
            elseif ($o.Top -ge $wb) { $wb = $wb - $Thick }
        }
    }
    return @{ Left = $wl; Top = $wt; Right = $wr; Bottom = $wb }
}

function Apply-Monitor {
    $w = Get-WallRect $script:monIndex $script:wallThick
    [CL.Core]::SetBounds($w.Left, $w.Top, $w.Right, $w.Bottom)
    Write-Log ('锁定区域 [{0},{1}]-[{2},{3}] 墙厚={4}' -f $w.Left, $w.Top, $w.Right, $w.Bottom, $script:wallThick)
}

Apply-Monitor
$script:hookOk = [CL.Core]::Start()
Write-Log ('鼠标钩子=' + $script:hookOk + '  错误码=' + [CL.Core]::HookError)
Write-Log ('全局热键=' + [CL.Core]::HotkeyOk)

$script:startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'CursorLock.lnk'

$script:ni = New-Object System.Windows.Forms.NotifyIcon
$script:icoPath = Join-Path $script:baseDir 'icon.ico'
$script:ni.Icon = [System.Drawing.SystemIcons]::Application
if (Test-Path $script:icoPath) {
    try {
        $script:ni.Icon = New-Object System.Drawing.Icon($script:icoPath, [System.Windows.Forms.SystemInformation]::SmallIconSize)
    }
    catch {
        Write-Log ('图标加载失败，用系统默认图标: ' + $_.Exception.Message)
    }
}
$script:ni.Text = '鼠标锁定'
$script:ni.Visible = $true

$script:menu = New-Object System.Windows.Forms.ContextMenuStrip

$script:miStatus = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miStatus.Enabled = $false

$script:miToggle = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miToggle.Text = '启用锁定 (Ctrl+Alt+L)'
$script:miToggle.Checked = $true

$script:miStrict = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miStrict.Text = '坐标回弹（1ms 强拦，游戏里别关）'
$script:miStrict.Checked = [CL.Core]::Strict

$script:miScreen = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miScreen.Text = '锁定到'

$script:miWall = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miWall.Text = '墙厚（离边界留多少像素）'

$script:miAuto = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miAuto.Text = '开机自动启动'
$script:miAuto.Checked = Test-Path $script:startupLnk

$script:miDiag = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miDiag.Text = '诊断信息…'

$script:miLog = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miLog.Text = '打开日志'

$script:miExit = New-Object System.Windows.Forms.ToolStripMenuItem
$script:miExit.Text = '退出'

$script:lastEscape = 0
$script:lastEscapeLog = (Get-Date).AddSeconds(-10)

function Update-Status {
    $state = '已暂停'
    if ([CL.Core]::Enabled) { $state = '已锁定' }
    $script:miToggle.Checked = [CL.Core]::Enabled
    $script:miStatus.Text = ('{0} · {1}' -f $state, (Get-MonitorLabel $script:monIndex))
    $tip = '鼠标锁定：' + $state
    if ($tip.Length -gt 60) { $tip = $tip.Substring(0, 60) }
    $script:ni.Text = $tip

    # 越界取证：最多每 5 秒记一条，避免刷爆日志
    $ec = [CL.Core]::EscapeCount
    if ($ec -ne $script:lastEscape) {
        $script:lastEscape = $ec
        if (((Get-Date) - $script:lastEscapeLog).TotalSeconds -ge 5) {
            $script:lastEscapeLog = Get-Date
            $src = '真实鼠标'
            if ([CL.Core]::LastEscapeFlags -eq -1) { $src = '其他程序直接搬光标(SetCursorPos)' }
            elseif ([CL.Core]::LastEscapeFlags -gt 0) { $src = '注入事件(' + [CL.Core]::LastEscapeFlags + ')' }
            Write-Log ('越界 #{0} 位置 {1},{2} 来源={3}' -f $ec, [CL.Core]::LastEscapeX, [CL.Core]::LastEscapeY, $src)
        }
    }
}

function Fill-ScreenMenu {
    $script:miScreen.DropDownItems.Clear()
    for ($i = 0; $i -lt $script:monitors.Count; $i++) {
        $item = New-Object System.Windows.Forms.ToolStripMenuItem
        $item.Text = Get-MonitorLabel $i
        $item.Tag = $i
        if ($i -eq $script:monIndex) { $item.Checked = $true }
        $item.Add_Click({
            $script:monIndex = [int]$this.Tag
            Apply-Monitor
            Fill-ScreenMenu
            Update-Status
        })
        [void]$script:miScreen.DropDownItems.Add($item)
    }
}

function Fill-WallMenu {
    $script:miWall.DropDownItems.Clear()
    foreach ($n in @(0, 8, 24, 48, 100)) {
        $item = New-Object System.Windows.Forms.ToolStripMenuItem
        if ($n -eq 0) { $item.Text = '0（贴着边界）' }
        else { $item.Text = ('{0} 像素' -f $n) }
        $item.Tag = $n
        if ($n -eq $script:wallThick) { $item.Checked = $true }
        $item.Add_Click({
            $script:wallThick = [int]$this.Tag
            Apply-Monitor
            Fill-WallMenu
            Update-Status
        })
        [void]$script:miWall.DropDownItems.Add($item)
    }
}

$script:miToggle.Add_Click({    [CL.Core]::SetEnabled(-not [CL.Core]::Enabled)
    Write-Log ('手动切换 启用=' + [CL.Core]::Enabled)
    Update-Status
})

$script:miStrict.Add_Click({
    $script:miStrict.Checked = -not $script:miStrict.Checked
    [CL.Core]::Strict = $script:miStrict.Checked
    Write-Log ('坐标回弹=' + $script:miStrict.Checked)
})

$script:miDiag.Add_Click({
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('CursorLock v3')
    [void]$sb.AppendLine('管理员权限：' + [CL.Core]::IsElevated())
    [void]$sb.AppendLine('鼠标钩子：' + [CL.Core]::HookOk + '（错误码 ' + [CL.Core]::HookError + '）')
    [void]$sb.AppendLine('热键 Ctrl+Alt+L：' + [CL.Core]::HotkeyOk)
    [void]$sb.AppendLine('坐标回弹：' + [CL.Core]::Strict + '（关掉会漏，别关）')
    [void]$sb.AppendLine('墙厚：' + $script:wallThick + ' px')
    [void]$sb.AppendLine('坐标虚拟化：' + $script:virtualized)
    [void]$sb.AppendLine('当前锁定：' + [CL.Core]::Enabled)
    [void]$sb.AppendLine('越界次数：' + [CL.Core]::EscapeCount)
    $src = '（无）'
    if ([CL.Core]::LastEscapeFlags -eq -1) { $src = '别的程序直接搬光标（不是鼠标事件）' }
    elseif ([CL.Core]::LastEscapeFlags -eq 0) { $src = '真实鼠标' }
    elseif ([CL.Core]::LastEscapeFlags -gt 0) { $src = '注入的鼠标事件（flags=' + [CL.Core]::LastEscapeFlags + '）' }
    [void]$sb.AppendLine('最近一次越界：' + [CL.Core]::LastEscapeX + ',' + [CL.Core]::LastEscapeY + ' 来源=' + $src)
    [void]$sb.AppendLine('锁定区域：' + (Get-MonitorLabel $script:monIndex))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('日志：' + $script:logPath)
    [void][System.Windows.Forms.MessageBox]::Show($sb.ToString(), 'CursorLock 诊断', 'OK', 'Information')
})

$script:miLog.Add_Click({
    Start-Process notepad.exe -ArgumentList ('"' + $script:logPath + '"')
})

$script:miAuto.Add_Click({
    if (Test-Path $script:startupLnk) {
        Remove-Item $script:startupLnk -Force -ErrorAction SilentlyContinue
        $script:miAuto.Checked = $false
    }
    else {
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($script:startupLnk)
        $sc.TargetPath = (Get-Command powershell.exe).Source
        $sc.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '"'
        $sc.WindowStyle = 7
        if (Test-Path $script:icoPath) { $sc.IconLocation = ($script:icoPath + ',0') }
        $sc.Save()
        $script:miAuto.Checked = $true
    }
})

$script:miExit.Add_Click({
    Write-Log '手动退出'
    [CL.Core]::Shutdown()
    $script:timer.Stop()
    $script:ni.Visible = $false
    $script:ni.Dispose()
    [System.Windows.Forms.Application]::ExitThread()
})

$script:ni.add_DoubleClick({
    [CL.Core]::SetEnabled(-not [CL.Core]::Enabled)
    Update-Status
})

[System.Windows.Forms.ToolStripItem[]]$menuItems = @(
    $script:miStatus,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miToggle,
    $script:miStrict,
    $script:miScreen,
    $script:miWall,
    $script:miAuto,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miDiag,
    $script:miLog,
    $script:miExit
)
$script:menu.Items.AddRange($menuItems)
$script:ni.ContextMenuStrip = $script:menu

$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 500
$script:timer.Add_Tick({ Update-Status })
$script:timer.Start()

Fill-ScreenMenu
Fill-WallMenu
Update-Status

if ($script:hookOk) {
    $tip = '鼠标已锁定。按 Ctrl+Alt+L 暂停/恢复。'
}
else {
    $tip = ('鼠标钩子安装失败（错误码 {0}），仅用系统裁剪。请右键图标看诊断信息。' -f [CL.Core]::HookError)
}
$script:ni.ShowBalloonTip(4000, 'CursorLock 已运行', $tip, [System.Windows.Forms.ToolTipIcon]::Info)

[System.Windows.Forms.Application]::Run()

[CL.Core]::Shutdown()
$script:timer.Stop()
$script:ni.Visible = $false
$script:ni.Dispose()
try { $script:mutex.ReleaseMutex() } catch { }
Write-Log '--- 已退出 ---'
