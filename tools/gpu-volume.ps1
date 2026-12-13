<#
.SYNOPSIS
  Manage the internal GPUUNLOCK ESP used by the stickless RTX 3090 Windows unlock.

.DESCRIPTION
  The unlock payload lives on a small FAT32 partition (default: 1 GiB) that is
  separate from the Windows ESP. That separation is mandatory: the wrapper
  refuses to run when the payload volume is the Windows system volume.

  Actions
    dump    List the payload volume, hashes of every file, tail of the newest log.
    deploy  Copy efi\AUTO.EFI and efi\UNLOCK-HEADLESS.EFI into \EFI\WindowsGPUUnlock\.
    verify  Verify the deployed files against checksums.txt and report free space.
    clean   Remove everything except the whitelisted payload + newest log/report.

  Must run elevated. The volume normally has no drive letter; the script
  assigns one temporarily and removes it again on exit.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action dump

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action deploy
#>
[CmdletBinding()]
param(
  [ValidateSet('dump', 'deploy', 'verify', 'clean')]
  [string]$Action = 'dump',
  [string]$VolumeLabel = 'GPUUNLOCK',
  [int]$KeepLogs = 5,
  [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'
$OutFile = Join-Path $env:TEMP 'gpu-volume-out.txt'
$lines = @()
function W($m) { $lines += $m; Write-Host $m }

function Get-PayloadVolume {
  $v = Get-Volume -FileSystemLabel $VolumeLabel -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $v) { throw "Volume with label $VolumeLabel not found. Is the payload partition created?" }
  if (-not $v.DriveLetter) {
    Add-PartitionAccessPath -InputObject ($v | Get-Partition) -AssignDriveLetter | Out-Null
    Start-Sleep -Milliseconds 900
    $v = Get-Volume -FileSystemLabel $VolumeLabel | Select-Object -First 1
  }
  if (-not $v.DriveLetter) { throw 'Could not assign a drive letter to the payload volume.' }
  return $v
}

function Release-Letter($v) {
  try {
    Remove-PartitionAccessPath -InputObject ($v | Get-Partition) -AccessPath "$($v.DriveLetter):\" -ErrorAction Stop
    W "drive letter $($v.DriveLetter): removed"
  } catch { W "note: could not remove drive letter ($($_.Exception.Message))" }
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'This script must run elevated (Administrator).'
}

$vol = Get-PayloadVolume
$root = "$($vol.DriveLetter):\"
W ('volume label=' + $vol.FileSystemLabel + ' drive=' + $vol.DriveLetter + ' size=' + $vol.Size + ' fs=' + $vol.FileSystem)
W ('free=' + [string]::Format('{0:N0} MB', ($vol.SizeRemaining / 1MB)))

switch ($Action) {
  'dump' {
    W '--- files ---'
    Get-ChildItem -LiteralPath $root -Force -Recurse -ErrorAction SilentlyContinue |
      Where-Object { -not $_.PSIsContainer } | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length)
        $h = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
        W ('{0,-52} {1,10} {2} {3}' -f $rel, $_.Length, $h, $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
      }
    $logRoot = Join-Path $root 'RTX3090-UNLOCK'
    if (Test-Path -LiteralPath $logRoot) {
      W '--- newest logs ---'
      Get-ChildItem -Path (Join-Path $logRoot 'HLS*.TXT'), (Join-Path $logRoot 'BOOT*.TXT') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 3 |
        ForEach-Object { W ('{0,-14} {1,10} {2}' -f $_.Name, $_.Length, $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')) }
      $newest = Get-ChildItem -Path (Join-Path $logRoot 'HLS*.TXT') -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if ($newest) { W ('--- tail of ' + $newest.Name + ' ---'); W ((Get-Content -LiteralPath $newest.FullName -Tail 20) -join "`r`n") }
      $rep = Get-ChildItem -Path (Join-Path $logRoot 'AUTO*\REPORT.TXT') -ErrorAction SilentlyContinue |
             Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if ($rep) { W ('--- ' + $rep.FullName.Substring($root.Length) + ' (status lines) ---'); W ((Select-String -LiteralPath $rep.FullName -Pattern 'FINAL|selector|SS0|SS1|status=' | Select-Object -Last 12 | ForEach-Object { $_.Line }) -join "`r`n") }
    }
  }

  'deploy' {
    $pairs = @(
      @{ Src = Join-Path $RepoRoot 'efi\AUTO.EFI';            Dst = Join-Path $root 'EFI\WindowsGPUUnlock\AUTO.EFI' },
      @{ Src = Join-Path $RepoRoot 'efi\UNLOCK-HEADLESS.EFI'; Dst = Join-Path $root 'EFI\WindowsGPUUnlock\UNLOCK-HEADLESS.EFI' }
    )
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'EFI\WindowsGPUUnlock') | Out-Null
    foreach ($p in $pairs) {
      Copy-Item -LiteralPath $p.Src -Destination $p.Dst -Force
      $hs = (Get-FileHash -LiteralPath $p.Src -Algorithm SHA256).Hash
      $hd = (Get-FileHash -LiteralPath $p.Dst -Algorithm SHA256).Hash
      W ('src ' + [IO.Path]::GetFileName($p.Src) + ' ' + $hs)
      W ('dst ' + $p.Dst + ' ' + $hd + ' bytes=' + (Get-Item -LiteralPath $p.Dst).Length)
      if ($hs -ne $hd) { throw "hash mismatch after copy: $($p.Dst)" }
    }
  }

  'verify' {
    $sums = Join-Path $RepoRoot 'checksums.txt'
    if (-not (Test-Path -LiteralPath $sums)) { throw "missing $sums" }
    $bad = 0
    Get-Content -LiteralPath $sums | Where-Object { $_ -match '^[0-9a-f]{64}' } | ForEach-Object {
      $sha, $rel = $_ -split '\s+\*?', 2
      $rel = $rel.Trim()
      if ($rel -notlike 'efi/*') { return }
      $target = Join-Path $root ($rel -replace '^efi/', 'EFI\WindowsGPUUnlock\' -replace '/', '\')
      if (-not (Test-Path -LiteralPath $target)) { W "MISSING $rel"; $bad++; return }
      $h = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLower()
      if ($h -ne $sha) { W "MISMATCH $rel"; $bad++ } else { W "ok       $rel" }
    }
    W ('free space: ' + [string]::Format('{0:N0} MB', ((Get-Volume -FileSystemLabel $VolumeLabel).SizeRemaining / 1MB)))
    if ($bad -gt 0) { W "FAILED: $bad file(s)"; }
  }

  'clean' {
    $logRoot = Join-Path $root 'RTX3090-UNLOCK'
    $logs = Get-ChildItem -Path (Join-Path $logRoot 'HLS*.TXT'), (Join-Path $logRoot 'BOOT*.TXT') -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending
    $logs | Select-Object -Skip $KeepLogs | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force; W ('removed log ' + $_.Name) }
    $dirs = Get-ChildItem -LiteralPath $logRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'AUTO*' } | Sort-Object LastWriteTime -Descending
    $dirs | Select-Object -Skip 3 | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force; W ('removed report dir ' + $_.Name) }
    W 'remaining:'
    Get-ChildItem -LiteralPath $root -Force -Recurse | Where-Object { -not $_.PSIsContainer } |
      ForEach-Object { W ('  ' + $_.FullName.Substring($root.Length) + ' ' + $_.Length) }
  }
}

Release-Letter $vol
Set-Content -LiteralPath $OutFile -Value $lines -Encoding utf8
W ('output written to ' + $OutFile)
