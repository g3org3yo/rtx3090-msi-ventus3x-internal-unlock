<#
.SYNOPSIS
  Register (or remove) the startup task that trims unlock boot logs.

.DESCRIPTION
  The pre-boot wrapper writes one ~0.9 MB log per boot onto the 1 GiB payload
  volume. Without trimming, the volume fills after ~1100 boots and the wrapper
  then refuses to unlock (EFI_VOLUME_FULL). This task runs as SYSTEM at every
  system start, keeps the newest logs, and deletes older ones.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\install-trim-task.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\install-trim-task.ps1 -Remove
#>
[CmdletBinding()]
param(
  [string]$TaskName = 'GPU Unlock Log Trim',
  [switch]$Remove,
  [switch]$RunNow
)

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'This script must run elevated (Administrator).'
}

if ($Remove) {
  schtasks /Delete /TN $TaskName /F
  Write-Host "task '$TaskName' removed"
  return
}

# Copy the trim script to a machine-wide path so SYSTEM can always read it.
$destDir = 'C:\ProgramData\gpu-unlock'
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$destScript = Join-Path $destDir 'trim-logs.ps1'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'trim-logs.ps1') -Destination $destScript -Force
Write-Host "trim script installed at $destScript"

$cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $destScript + '"'
schtasks /Create /TN $TaskName /TR $cmd /SC ONSTART /RU SYSTEM /RL HIGHEST /F
if ($RunNow) {
  schtasks /Run /TN $TaskName
  Start-Sleep -Seconds 5
  Get-ScheduledTaskInfo -TaskName $TaskName | Format-List TaskName, LastRunTime, LastTaskResult
}
