# Keep the internal payload volume from filling up with boot logs.
#
# Why: the pre-boot wrapper writes a NEW log file on every boot
# (HLS000000.TXT, HLS000001.TXT, ...). A single log is ~0.9 MB, so a 1 GiB
# volume fills after roughly 1100 boots. A full volume makes the wrapper fail
# with EFI_VOLUME_FULL and the unlock is skipped for that boot.
#
# This script keeps the newest $KeepLogs logs and $KeepDirs report folders and
# deletes the rest. Install it with tools\install-trim-task.ps1 so it runs at
# every system start as SYSTEM.

$KeepLogs = 5
$KeepDirs = 3
$VolumeLabel = 'GPUUNLOCK'

$vol = Get-Volume -FileSystemLabel $VolumeLabel -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $vol) { Write-Output "no $VolumeLabel volume"; exit 0 }
if (-not $vol.DriveLetter) {
  Add-PartitionAccessPath -InputObject ($vol | Get-Partition) -AssignDriveLetter -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 800
  $vol = Get-Volume -FileSystemLabel $VolumeLabel | Select-Object -First 1
}
if (-not $vol.DriveLetter) { Write-Output 'no drive letter'; exit 0 }

$root = "$($vol.DriveLetter):\RTX3090-UNLOCK"
if (-not (Test-Path -LiteralPath $root)) { Write-Output 'no log root'; exit 0 }

$logs = Get-ChildItem -Path (Join-Path $root 'HLS*.TXT'), (Join-Path $root 'BOOT*.TXT') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
$removed = 0
$logs | Select-Object -Skip $KeepLogs | ForEach-Object {
  Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue; $removed++
}

$dirs = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'AUTO*' } | Sort-Object LastWriteTime -Descending
$dirs | Select-Object -Skip $KeepDirs | ForEach-Object {
  Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue; $removed++
}

$free = (Get-Volume -FileSystemLabel $VolumeLabel | Select-Object -First 1).SizeRemaining
Write-Output ("kept {0} logs / {1} dirs, removed {2}, free {3:N0} MB" -f `
  [Math]::Min($logs.Count, $KeepLogs), [Math]::Min($dirs.Count, $KeepDirs), $removed, ($free / 1MB))
