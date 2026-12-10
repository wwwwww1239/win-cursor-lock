Set sh = CreateObject("WScript.Shell")
p = Replace(WScript.ScriptFullName, "start-cursor-lock.vbs", "CursorLock.ps1")
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & p & """", 0, False
