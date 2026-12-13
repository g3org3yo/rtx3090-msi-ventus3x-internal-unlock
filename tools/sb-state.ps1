<#
.SYNOPSIS
    Read-only dump of the firmware's Secure Boot state and every enrolled certificate.

.DESCRIPTION
    Prints:
      * the Secure Boot on/off state (two independent sources),
      * firmware identification,
      * one row per X.509 certificate in PK / KEK / db / dbx, with subject and issuer.

    Requires an elevated PowerShell session, because Get-SecureBootUEFI is an admin-only cmdlet.
    Nothing is written to the firmware and nothing is modified locally.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\sb-state.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Continue'

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole] 'Administrator')
if (-not $isAdmin) {
    Write-Host 'Reading UEFI variables needs an elevated shell. Re-run from an Administrator prompt.' -ForegroundColor Yellow
    exit 1
}

Write-Host ''
Write-Host '=== Secure Boot state ===' -ForegroundColor Cyan
try { 'Confirm-SecureBootUEFI = {0}' -f (Confirm-SecureBootUEFI) } catch { 'Confirm-SecureBootUEFI = <unavailable>' }
try { 'UEFISecureBootEnabled  = {0}' -f (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction Stop).UEFISecureBootEnabled } catch { 'UEFISecureBootEnabled  = <unavailable>' }
try {
    $bios = Get-CimInstance Win32_BIOS
    'BIOS                   = {0} {1} ({2:d})' -f $bios.Manufacturer, $bios.SMBIOSBIOSVersion, $bios.ReleaseDate
} catch { }

# EFI_SIGNATURE_LIST layout:
#   SignatureType GUID (16) | SignatureListSize (4) | SignatureHeaderSize (4) |
#   SignatureSize (4) | [header ...] | [signature ...]*
# Every EFI_SIGNATURE_DATA is OwnerGuid (16) followed by the certificate or hash.
$x509Guid = ([Guid]'a5c059a1-94e4-4aa7-87b5-ab155c2bf072').ToByteArray()

function Get-Certificates {
    param([byte[]] $Bytes)

    $certs = New-Object System.Collections.Generic.List[byte[]]
    $ms = New-Object System.IO.MemoryStream (,$Bytes)
    $br = New-Object System.IO.BinaryReader ($ms)

    while (($ms.Length - $ms.Position) -ge 28) {
        $start = $ms.Position
        $guid = $br.ReadBytes(16)
        $listSize = $br.ReadUInt32()
        $hdrSize = $br.ReadUInt32()
        $sigSize = $br.ReadUInt32()

        if ($listSize -lt 28 -or ($start + $listSize) -gt $Bytes.Length) { break }

        $isX509 = (@(Compare-Object $guid $x509Guid -SyncWindow 0).Count -eq 0)
        if ($isX509 -and $sigSize -gt 20) {
            $ms.Position = $start + 28 + $hdrSize
            while ((($start + $listSize) - $ms.Position) -ge $sigSize) {
                $chunk = $br.ReadBytes([int]$sigSize)
                # skip the OwnerGuid prefix when it is present
                if ($chunk[0] -ne 0x30 -and $chunk.Length -gt 16) {
                    $chunk = [byte[]]($chunk[16..($chunk.Length - 1)])
                }
                if ($chunk.Length -ge 256) { $certs.Add($chunk) }
            }
        }
        $ms.Position = $start + [int]$listSize
    }
    $br.Dispose()
    $ms.Dispose()
    return $certs
}

function Get-CertSubject {
    param([byte[]] $Der)
    try {
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (,$Der)
        return ('{0}   [issuer: {1}]' -f $cert.Subject, $cert.Issuer)
    } catch {
        return ('<unparseable, {0} bytes>' -f $Der.Length)
    }
}

foreach ($name in 'PK', 'KEK', 'db', 'dbx') {
    Write-Host ''
    Write-Host ("=== {0} ===" -f $name) -ForegroundColor Cyan
    try {
        $v = Get-SecureBootUEFI -Name $name -ErrorAction Stop
    } catch {
        '  <not present or not readable>'
        continue
    }
    $attrs = (([string]$v.Attributes) -replace '\s+', ' ')
    '  attributes = {0}' -f $attrs
    '  bytes      = {0}' -f $v.Bytes.Length

    try { $certs = @(Get-Certificates -Bytes $v.Bytes) } catch { '  parse error: {0}' -f $_.Exception.Message; continue }

    if ($certs.Count -eq 0) {
        '  no X.509 certificates (SHA-256 hashes only, or empty)'
    } else {
        for ($i = 0; $i -lt $certs.Count; $i++) {
            '  [{0,2}] {1}' -f ($i + 1), (Get-CertSubject -Der $certs[$i])
        }
    }
}
Write-Host ''
