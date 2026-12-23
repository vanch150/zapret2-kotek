try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$ErrorActionPreference = 'Stop'
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $child = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs -Wait -PassThru
        if ($child.ExitCode) { throw 'Восстановление не завершено. Проверь, не идёт ли обновление.' }
        exit 0
    }
    . (Join-Path $PSScriptRoot 'update_files.ps1')
    Restore-Z2InterruptedUpdate (Split-Path -Parent $PSScriptRoot)
} catch { Write-Host "Обновление занято или откат невозможен: $_"; exit 1 }
