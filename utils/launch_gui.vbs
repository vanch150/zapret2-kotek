Option Explicit
Dim fso, sh, shellApp, sys32, rootDir, rootArg, guiPath, psExe, psArgs, fltmcCmd, rc

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

rootDir = fso.GetParentFolderName(fso.GetParentFolderName(WScript.ScriptFullName))
sys32 = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32"
psExe = sys32 & "\WindowsPowerShell\v1.0\powershell.exe"

' The GUI file itself may need to be restored.
If fso.FileExists(fso.BuildPath(rootDir, ".update_in_progress")) Then
    Dim recPath, recRc
    recPath = fso.BuildPath(rootDir, "utils\recover_update.ps1")
    If Not fso.FileExists(recPath) Then
        MsgBox "[E506] Missing recovery file: " & recPath, vbCritical, "Zapret2 Kotek"
        WScript.Quit 1
    End If
    On Error Resume Next
    recRc = sh.Run("""" & psExe & """ -NoProfile -ExecutionPolicy Bypass -File """ & recPath & """ -ShowError", 0, True)
    If Err.Number <> 0 Then recRc = 1
    On Error GoTo 0
    If recRc <> 0 Then
        ' Exit 2 means the recovery script already displayed the localized error.
        If recRc <> 2 Then MsgBox "[E506] Recovery failed. Try !_START_KOTEK.bat after the update finishes.", vbCritical, "Zapret2 Kotek"
        WScript.Quit 1
    End If
End If

guiPath = fso.BuildPath(rootDir, "utils\gui_app.ps1")
If Not fso.FileExists(guiPath) Then
    MsgBox "Missing file: " & guiPath, vbCritical, "Zapret2 Kotek"
    WScript.Quit 1
End If

rootArg = rootDir
If Right(rootArg, 1) = "\" Then rootArg = rootArg & "\"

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
