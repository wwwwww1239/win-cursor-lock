# 强制停止 CursorLock，并释放系统鼠标裁剪（防止被强杀后鼠标仍被限制）
$ErrorActionPreference = 'SilentlyContinue'

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*CursorLock.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

Start-Sleep -Milliseconds 300

try {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.Cursor]::Clip = [System.Drawing.Rectangle]::Empty
}
catch { }

Write-Host 'CursorLock 已停止。'
Start-Sleep -Seconds 1
