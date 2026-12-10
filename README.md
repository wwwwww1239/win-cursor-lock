# CursorLock

<img src="icon.png" width="88" align="right" alt="CursorLock icon">

**本意就是为了接多屏时防止鼠标飞到副屏去**，同时让**所有屏幕都正常亮着**。专为「全屏游戏里鼠标甩到副屏 / 点击屏幕边缘却误点到副屏软件」这类场景而写。

免安装、无依赖：直接运行编译好的 `CursorLock.exe`（也提供纯 PowerShell 脚本版），只调用几个 Win32 User32 API，不联网、不装驱动、不改系统文件。

> English: A lightweight Windows tray app that keeps the mouse cursor on one monitor while **all monitors stay on**—built to stop the cursor from flying onto secondary displays during fullscreen games or edge clicks. No install, no dependencies, no drivers. It hooks `WH_MOUSE_LL` and **swallows** out-of-bounds moves instead of correcting them afterwards, which is why fast flicks cannot escape.

## 为什么不用现成的

DisplayFusion 的「锁定鼠标」用鼠标钩子做**事后纠正**，遇到管理员权限的程序（UIPI 过滤）、独占全屏游戏（raw input）、混合 DPI 时会漏。本工具做了三件事：

| 层 | 机制 | 作用 |
|---|---|---|
| 1 | 低级鼠标钩子，**吞掉**越界事件 | 逐报文拦截，没有时间空窗。快的只是报文变密，不是采样变稀 |
| 2 | `ClipCursor`，定期重申（变更立即生效） | 前台游戏抢焦点、串流软件抓鼠标都会重置裁剪 |
| 3 | 16ms 坐标回弹（**默认关闭**） | 兜底用，专治「没走鼠标事件」的移动：串流、远程桌面、程序自己调 `SetCursorPos` |

关键在第 1 层：**只改坐标是不够的**，事件放行后还会有环节把位置算回去，一帧就露到界外；`return 1` 让事件在钩子处终止，系统根本收不到这次移动。

## 快速开始

### 方式一：脚本版（免编译，改起来方便）

1. 把本目录全部文件放在同一个文件夹
2. 双击 `start-cursor-lock.vbs`（无黑窗，普通权限）
3. 目标程序是**管理员权限**运行的（游戏、硬件工具）时，改用 `start-cursor-lock-admin.vbs`（会弹 UAC）——否则 UIPI 会把钩子过滤掉
4. 托盘出现图标即生效，`Ctrl+Alt+L` 或双击图标暂停/恢复

> `.vbs` 只是启动器，不是打包方式：它的唯一作用是**不闪黑窗口**地启动 `powershell.exe`。逻辑都在 `CursorLock.ps1` 里。

### 方式二：exe 版（推荐用于分发）

`src/` 下是同一套逻辑的独立 C# 工程，编译出一个真正的 `CursorLock.exe`：

```
双击 src\build.cmd
```

用的是 Windows 自带的 .NET Framework 4 编译器（`%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\`），**不需要装 SDK、不需要 Visual Studio、不联网**。产物约 40 KB，图标已用 `/win32icon` 编进去。

exe 版比脚本版好在哪：

| | 脚本版 | exe 版 |
|---|---|---|
| 双击即用 | 要先过执行策略，可能被拦 | 直接运行 |
| 杀软误报 | 运行时 `Add-Type` 编译，启发式容易报 | 一次编译，静态可查 |
| 释放文件 | 无 | 无（不落地临时文件） |
| 图标 | 靠 vbs 无图标 | 有，资源管理器里正常显示 |
| 开机自启 | 快捷方式 | 直接写 HKCU Run 键 |

> 注意：不要用 IExpress / 自解压包 / 脚本封装器来做 exe。那类产物（自解压 + 释放脚本）恰恰是杀软最敏感的特征，比原样发布脚本更容易被拦，而且体积大几倍。

exe 版仍需和 `icon.ico` 放在同一目录（启动时读取），想彻底单文件就把 `icon.ico` 一起发。

## 托盘菜单

| 项 | 说明 |
|---|---|
| 启用锁定 | 快捷键 `Ctrl+Alt+L`，双击图标同效 |
| 坐标回弹 | 第 3 层兜底，**默认关闭**。遇到 `SetCursorPos` 强行搬光标或串流/远程桌面漏网时再打开 |
| 锁定到 | 多显示器时选择锁在哪块屏；支持上/下/左/右任意方向副屏，插拔或改排列自动刷新 |
| 墙厚 | 光标停在离边界多少像素：`0 / 8 / 24 / 48 / 100`。默认 `8`，用来防止误点隔壁屏 |
| 开机自动启动 | exe 版写入 `HKCU\...\Run`，脚本版放启动快捷方式，可随时取消 |
| 诊断信息 | 钩子状态、越界次数、**越界来源**、DPI 虚拟化状态 |
| 打开日志 | `CursorLock.log`（超过 1 MB 自动轮转为 `CursorLock.log.old`） |

> exe 版会自动记住「锁定到 / 墙厚 / 坐标回弹」设置（保存在 `HKCU\Software\CursorLock`），并支持 Per-Monitor DPI v2（混合缩放多屏更准确）。

## 还是漏怎么办

先看「诊断信息」里的**越界来源**，它能直接指出是谁在动光标：

| 来源 | 含义 | 对策 |
|---|---|---|
| 真实鼠标 | 钩子没拦住 | 提权启动；降低鼠标回报率（8000Hz 的任何钩子都吃力） |
| 注入事件 (1/2) | 别的软件用 `SendInput` 造事件 | 串流 / 宏 / 自动化工具，关掉对应功能 |
| 其他程序直接搬 | 不是鼠标事件，是 `SetCursorPos` | 钩子天生管不到，只能靠第 3 层回弹 |

常见坑：

- **别和 DisplayFusion 的鼠标锁定同时开**，两套钩子互抢，谁都不稳
- 独占全屏（Exclusive Fullscreen）游戏直接读硬件，系统光标不参与 → 改「无边框窗口」
- 远程桌面 / 虚拟机 / 虚拟显示器（如串流虚拟屏）的鼠标是注入的，本地钩子管不到那部分
- 实在不行还能直接禁用显示器：`Disable-PnpDevice -InstanceId 'ROOT\DISPLAY\0000'`（那个屏就不亮了）

## 文件

```
CursorLock.ps1                脚本版主程序
src/CursorLock.cs             exe 版主程序（C#，同一套逻辑）
src/build.cmd                 一键编译 exe
icon.ico / icon.png           图标（7 个尺寸，16→256）
start-cursor-lock.vbs         静默启动（脚本版）
start-cursor-lock-admin.vbs   提权启动（脚本版）
start-cursor-lock-debug.cmd   带控制台启动，排错用
stop-cursor-lock.cmd          强制停止并释放鼠标裁剪
tools/make_icon.py            从一张图生成多尺寸 ico（GDI+ / ctypes，无需 Pillow）
```

## 重新生成图标

```
python tools/make_icon.py "源图.jpg" .
```

只用 ctypes 调 GDI+，不需要 Pillow、不需要 Add-Type、不依赖任何第三方包。

## 限制

- Windows only（依赖 `WH_MOUSE_LL`、`ClipCursor`）
- 需要 PowerShell 5.1（Win10/11 自带）
- 运行时会用 `Add-Type` 在内存里编译一段 C#，部分杀软会启发式误报，源码就在 `CursorLock.ps1` 里

## 许可

MIT
