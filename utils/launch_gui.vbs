Option Explicit
Dim fso, sh, shellApp, sys32, rootDir, rootArg, guiPath, psExe, psArgs, fltmcCmd, rc

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

rootDir = fso.GetParentFolderName(fso.GetParentFolderName(WScript.ScriptFullName))
guiPath = fso.BuildPath(rootDir, "utils\gui_app.ps1")
If Not fso.FileExists(guiPath) Then WScript.Quit 1

rootArg = rootDir
If Right(rootArg, 1) = "\" Then rootArg = rootArg & "\"

sys32 = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32"
psExe = sys32 & "\WindowsPowerShell\v1.0\powershell.exe"
psArgs = "-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & guiPath & """ -Root """ & rootArg & """"

fltmcCmd = """" & sys32 & "\fltmc.exe"""
On Error Resume Next
rc = sh.Run(fltmcCmd, 0, True)
If Err.Number <> 0 Then rc = 1
On Error GoTo 0

If rc = 0 Then
    sh.CurrentDirectory = rootDir
    sh.Run """" & psExe & """ " & psArgs, 0, False
Else
    On Error Resume Next
    Set shellApp = CreateObject("Shell.Application")
    shellApp.ShellExecute psExe, psArgs, rootDir, "runas", 0
    On Error GoTo 0
End If
