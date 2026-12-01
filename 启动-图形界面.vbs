' gh-dl GUI launcher - starts the WPF window with no console box.
Option Explicit
Dim fso, sh, dir, ps, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh  = CreateObject("WScript.Shell")

dir = fso.GetParentFolderName(WScript.ScriptFullName)
ps  = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

If fso.FileExists(ps) = False Then
    MsgBox "Cannot find powershell.exe. Please run the .bat launcher instead.", 16, "gh-dl"
    WScript.Quit 1
End If

cmd = """" & ps & """" & " -NoProfile -ExecutionPolicy Bypass -File """ & dir & "\gh-dl-ui.ps1" & """"
' 0 = hidden window, False = do not wait
sh.Run cmd, 0, False
