param([switch]$ShowError)
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$delegated = $false
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $style = if ($ShowError) { 'Hidden' } else { 'Normal' }
        $child = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs -WindowStyle $style -Wait -PassThru
        $delegated = $true
        if ($child.ExitCode) { throw 'Не удалось восстановить файлы и службы. Подробности в bin\logs\kotek_errors.log.' }
        exit 0
    }
    . (Join-Path $PSScriptRoot 'update_files.ps1')
    Restore-Z2InterruptedUpdate $root
} catch {
    $detail = $_.Exception.Message
    if (-not $delegated) {
        try {
            . (Join-Path $PSScriptRoot 'common.ps1')
            Write-Z2ErrorLog $root 'E506' $detail
        } catch {}
    }
    $hint = 'Если обновление ещё идёт, дождитесь его окончания. Затем снова запустите !_START_KOTEK.bat от имени администратора. Сохраните резервную копию в папке «.rollback-…».'
    $message = "[E506] Восстановление не завершено.`r`n$detail`r`n`r`n$hint"
    Write-Host $message -ForegroundColor Red
    if ($ShowError) {
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            [void][Windows.Forms.MessageBox]::Show($message, 'Zapret2 Kotek', 'OK', 'Error')
            exit 2
        } catch {}
    }
    exit 1
}
