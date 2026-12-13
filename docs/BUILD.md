# Building from source

The prebuilt binaries in `efi/` are the ones validated on the reference machine. Rebuild only if you
change something — and remember: **changing the child invalidates the wrapper's contract**.

## Toolchain

| Tool | Version used | Notes |
|---|---|---|
| clang | 23.1.7 (LLVM, `C:\Program Files\LLVM\bin`) | needs `--target=x86_64-unknown-windows`, freestanding |
| lld-link | same LLVM install | `-subsystem:efi_application -entry:efi_main` |
| python | 3.13 | build scripts and host test suite |
| PowerShell | 5.1 / 7 | build drivers |

No Visual Studio, no EDK2 checkout, no MSVC required: the tree compiles freestanding with clang and
links with lld.

## Get upstream, apply the patches

```powershell
git clone https://github.com/windows-GPU-UNLOCK/Windows-GPU-UNLOCK.git
cd Windows-GPU-UNLOCK
git checkout 7341e51        # commit the patches were produced against
git apply ..\rtx3090-internal-esp-unlock\patches\*.patch
```

The four patches are the whole delta:

| Patch | Files | What it changes |
|---|---|---|
| `0001-build-profile-local-flag` | `boot/build-automatic.ps1` | passes `-DGU_PROFILE_LOCAL` so the machine profile constants are compiled in |
| `0002-single-rtx-console-diagnostics` | `boot/prepare-console.c`, `boot/full-release.c`, `boot/flow.h` | adds the single-RTX console branch diagnostics (`disp-*` records) and keeps `GuDiagRecord` self-contained for host tests |
| `0003-headless-child-contract-and-prepare` | `boot/handoff.c` | headless child name, contract include, partition/handoff logging |
| `0004-allow-local-internal-build` | `unlock/build.ps1` | explicit `-AllowLocalInternal` override so the `local` profile can produce an internal (non-USB) child |

Two optional patches carry the Secure-Boot-ON variant (`../efi/sb-on/`). They are **not** part of the
validated build in `../efi/`; apply them only if you want the child to run with Secure Boot enabled:

| Patch | Files | What it changes |
|---|---|---|
| `0005-secure-boot-on-child` | `unlock/app.c` | the child's `SecureBoot` gate becomes a log line instead of `EFI_SECURITY_VIOLATION` |
| `0006-release-started-werror` | `boot/handoff.c` | references `ReleaseStarted` so a non-USB wrapper still compiles under `-Werror` |

`efi/sb-on/` was produced with `0001`–`0006` applied; the reproduction check in
[`SECURE-BOOT.md`](SECURE-BOOT.md#path-b--a-child-that-does-not-gate-on-secure-boot) shows that
`0001`–`0004` alone rebuild the shipped child byte for byte.

Full files after the patches are in [`../src/`](../src) for reading without applying anything.

## Build the child (stage 2)

```powershell
cd internal-boot\unlock
powershell -ExecutionPolicy Bypass -File build.ps1 `
  -Clang "C:\Program Files\LLVM\bin\clang.exe" `
  -LldLink "C:\Program Files\LLVM\bin\lld-link.exe" `
  -Python python `
  -ExperimentalUnlock -StockProfile entryLatchedSs1Full `
  -InternalBoot -AutomaticBoot -HeadlessResearch `
  -HardwareProfile local -AllowLocalInternal
```

Output:

```
build\experimental\entryLatchedSs1Full\internal\automatic\headless-research\
  RTX3090-EXPERIMENTAL-entryLatchedSs1Full-INTERNAL-AUTO-HEADLESS-RESEARCH.EFI
```

Three things about this command:

* `-HeadlessResearch` is mandatory with `-HardwareProfile local` here: without it the produced child
  is the USB variant.
* `-AllowLocalInternal` is a named override, not a general relaxation. It only permits
  `local` + `InternalBoot` to use the internal write path.
* The build is evidence-gated: it runs (or verifies) the host test suite and refuses to produce a
  binary if the source tree changed while the tests ran. Expect a message like
  `Sources or profile changed while the tests ran; rerun` if you edit files during the run.

## Build the wrapper (stage 1)

```powershell
cd internal-boot\boot
powershell -ExecutionPolicy Bypass -File build-automatic.ps1 `
  -Clang "C:\Program Files\LLVM\bin\clang.exe" `
  -LldLink "C:\Program Files\LLVM\bin\lld-link.exe"
```

The compile line must contain:

```
-DGU_FULL_UNLOCK -DGU_AUTOMATIC_BOOT -DGU_PROFILE_LOCAL
-DGU_HEADLESS_RESEARCH -DGU_SINGLE_RTX_CONSOLE
```

`AUTO.EFI` (44,032 B on the reference build) lands in `build\automatic\AUTO.EFI`.

## Fix the contract, then rebuild the wrapper

`build-automatic.ps1` regenerates `build/automatic/child-contract.h` on every run, but the headless
contract is written by the child build and must be refreshed by hand when the child changes:

```powershell
$child = 'internal-boot\unlock\build\...\RTX3090-...-INTERNAL-AUTO-HEADLESS-RESEARCH.EFI'
$sha = (Get-FileHash $child -Algorithm SHA256).Hash.ToLower()
$len = (Get-Item $child).Length
@"
/* Local headless child contract; GPL-2.0-only. */
#define GU_UNLOCK_SHA256 "$sha"
#define GU_UNLOCK_BYTES $len
"@ | Set-Content internal-boot\boot\build\headless\child-contract.h -Encoding ascii
# then rebuild the wrapper so it embeds the new values
```

Order matters: **child → contract → wrapper**. Doing it the other way round ships a pair that fails
with `EFI_CRC_ERROR`.

## Verify a build before deploying

Cheap, meaningful checks on the produced wrapper:

```powershell
$b = [IO.File]::ReadAllBytes('build\automatic\AUTO.EFI')
function Has($s) { $u = [Text.Encoding]::Unicode.GetBytes($s); $i = 0
  while ($i -le $b.Length - $u.Length) { if (-not (Compare-Object $b[$i..($i+$u.Length-1)] $u -SyncWindow 0)) { return $true }; $i++ }
  return $false }
Has 'UNLOCK-HEADLESS.EFI'   # must be true in a headless wrapper
Has 'HLS000000.TXT'         # headless log name
```

The `disp-single-mode` and `disp-flags` strings are the quickest proof that the single-RTX branch was
compiled in — their absence was the first symptom of the missing flag.

## Reproducibility

Builds are deterministic given the same toolchain and the same tree: the reference build hashes are
AUTO.EFI `9c5bbad1…4a3e` and child `c5dcbf01…fc16`. A different clang or a different tree produces
different hashes — that is expected, and it means you must deploy *your* pair together, not mix with
`efi/`.
