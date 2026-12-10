' CursorLock - launch with administrator rights (triggers a UAC prompt).
' Use this when the foreground app runs elevated (games, hardware tools),
' otherwise UIPI filters our mouse hook out and the lock stops working.
Option Explicit

Dim sh, fso, p
Set sh = CreateObject("Shell.Application")
Set fso = CreateObject("Scripting.FileSystemObject")

p = Replace(WScript.ScriptFullName, "start-cursor-lock-admin.vbs", "CursorLock.ps1")

If Not fso.FileExists(p) Then
    MsgBox "CursorLock.ps1 was not found next to this script:" & vbCrLf & vbCrLf & p, 16, "CursorLock"
    WScript.Quit 1
End If

On Error Resume Next
sh.ShellExecute "powershell.exe", "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & p & """", "", "runas", 0
If Err.Number <> 0 Then
    MsgBox "Elevation failed or was cancelled by the user. Error " & Hex(Err.Number) & ": " & Err.Description, 16, "CursorLock"
    WScript.Quit 1
End If
On Error Goto 0
