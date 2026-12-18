# Stickless RTX 3090 Windows Unlock — internal ESP + GRUB

[![release](https://img.shields.io/github/v/release/g3org3yo/rtx3090-msi-ventus3x-internal-unlock?label=download)](https://github.com/g3org3yo/rtx3090-msi-ventus3x-internal-unlock/releases/latest)
[![license](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

**Ready-made package:** [v1.1.1 release](https://github.com/g3org3yo/rtx3090-msi-ventus3x-internal-unlock/releases/latest) —
tested EFI pairs (both Secure Boot off and Secure Boot ON), deployment/verification tools and docs in one zip. Nothing to compile. The only
thing you supply yourself is the five NVIDIA firmware assets (not redistributable, hashes in
[`docs/INSTALL.md`](docs/INSTALL.md#2-payload-assets)).

Run the [Windows-GPU-UNLOCK](https://github.com/windows-GPU-UNLOCK/Windows-GPU-UNLOCK) pre-boot
unlock **without a USB stick**, by keeping the payload on a dedicated 1 GiB FAT32 partition on the
internal disk and chainloading it from GRUB.

Physically validated on one machine: ASUS TUF X570-Plus (no iGPU), MSI RTX 3090 Ventus 3X OC,
Windows 11 Pro. Verified result: **111.49 TFLOPS FP16 GEMM vs 60.38 stock = 1.85x**.

**Works with Secure Boot enabled.** Two validated payloads ship here:

| Payload | Secure Boot | Child | Wrapper |
|---|---|---|---|
| `efi/` | **off** (or Other OS key mode) | `c5dcbf01…` stock child, refuses when `SecureBoot=1` | `9c5bbad1…` signed |
| `efi/sb-on/` | **on** (Windows UEFI Mode) | `329bd0b6…` child that records the state instead of refusing | `cc8f4d70…` unsigned in repo, sign it yourself |

The Secure Boot-on variant was booted on 2026-12-14 and completed the transaction
(`FINAL status=0 stage=transaction attempted=1`); the difference, the reasoning and the exact deploy
order are in [`docs/SECURE-BOOT.md`](docs/SECURE-BOOT.md#path-b--a-child-that-does-not-gate-on-secure-boot).

**Contributed upstream:** this route is documented as evidence for the upstream project in
[PR #635](https://github.com/windows-GPU-UNLOCK/Windows-GPU-UNLOCK/pull/635)
(`evidence/x570-plus-3090-ventus-internal-grub/`, merged 2026-12-14 in `c877c71`, covering the
unpatched Secure Boot-off build), alongside the earlier USB-route report in
[issue #316](https://github.com/windows-GPU-UNLOCK/Windows-GPU-UNLOCK/issues/316). The Secure
Boot-on variant (`efi/sb-on/`) is local to this repository and not proposed as an upstream source
change.

```
GRUB menu
 ├─ Windows 11 - RTX 3090 unlocked   → chainloads /\EFI\WindowsGPUUnlock\AUTO.EFI
 └─ Windows 11 - stock               → chainloads \EFI\Microsoft\Boot\bootmgfw.efi
```

The wrapper runs before Windows, writes the vGPU scheduling selectors, verifies them, then hands
off to `bootmgfw.efi` in the same boot. No USB, no driver modification, no permanent BIOS change.

---

## Result on the reference machine

| Precision | Stock | Unlocked | Ratio |
|---|---|---|---|
| FP16 tensor | 60.38 TFLOPS | **111.49 TFLOPS** | **1.85x** |
| BF16 tensor | 60.36 TFLOPS | **114.55 TFLOPS** | 1.90x |
| TF32 tensor | 31.83 TFLOPS | **55.67 TFLOPS** | 1.75x |
| FP32 CUDA cores | 21.74 TFLOPS | 22.38 TFLOPS | 1.03x (unchanged, as expected) |

A second independent run measured FP16 110.24 TFLOPS (1.83x); see [`docs/BENCHMARKS.md`](docs/BENCHMARKS.md).

Hardware evidence from the successful boot ([`evidence/REPORT.TXT`](evidence/REPORT.TXT), quoted verbatim):

```
entry selectors: latched_once=1 SS0=0x70240130 SS1=0 SS0target=0x88888888 SS1policy=full SS1target=0x8
pre-FLR selectors: ss0=0x88888888 expected=0x88888888 ss1=0x8 expected=0x8
post-FLR SEC2 reset released, GSP halted, BME=0 pending=0 WPR2=1ffffe00:00000000 SS0=88888888 SS1=00000008
FINAL status=0 stage=transaction attempted=1 driver_release=0 clean=1
```

Full pre-boot chain ([`evidence/HLS000000.TXT`](evidence/HLS000000.TXT), verbatim, values are
`EFI_STATUS` codes):

```
disp-gop-count          status=0x0000000000000001
disp-single-mode        status=0x0000000000000001
console-prepare-preflight status=0x0000000000000000
full-preparation-result   status=0x0000000000000000
original-unlock-return    status=0x0000000000000000
verify-complete           status=0x0000000000000000
```

---

## Why this repository exists

The upstream project ships two flavours of the same unlock:

* a **USB** build — boot the stick, the stick unlocks the GPU and then starts Windows;
* an **internal** build — payload on an internal partition, started from the firmware or a boot loader.

The USB build worked first time. Porting it to internal storage took four separate fixes, each of
which produced a different (and initially opaque) failure. All four are documented here with the
exact symptom, the exact error code, and the exact fix:

| # | Problem | Symptom | Fix |
|---|---|---|---|
| 1 | Built without the machine profile | profile constants wrong (`0xf5000000`) → cold check rejects the GPU | build with `-DGU_PROFILE_LOCAL` |
| 2 | Built without the headless / single-GPU console flags | `console-prepare-preflight=0x8000000000000003` (EFI_UNSUPPORTED), "HANDOFF STOPPED" | add `-DGU_HEADLESS_RESEARCH -DGU_SINGLE_RTX_CONSOLE` |
| 3 | Child payload `UNLOCK-HEADLESS.EFI` missing from the volume | wrapper loads `UNLOCK-HEADLESS.EFI`, volume had only `UNLOCK-AUTO.EFI` | build and deploy the internal headless child |
| 4 | Child contract pointed at the **USB** child | size/SHA gate rejects the child (`EFI_CRC_ERROR`) | regenerate `build/headless/child-contract.h` from the internal child |

See [`docs/DEVELOPMENT-LOG.md`](docs/DEVELOPMENT-LOG.md) for the full debugging trail and
[`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) for the error-code table.

---

## Repository layout

```
efi/                     prebuilt, tested binaries
  AUTO.EFI               44,032 B  wrapper: partition checks, console release, child load, Windows handoff
  UNLOCK-HEADLESS.EFI    69,632 B  child: the actual firmware transaction
src/boot/                source files this port touches (full text, upstream + our changes)
src/unlock/              child build script
patches/                 the same changes as patches against upstream 7341e51
tools/                   deployment, verification, log trimming, benchmark, Secure Boot state dump (sb-state.ps1)
tools/grub/custom.cfg    GRUB menu entries (unlocked + stock)
evidence/                real logs from the successful boot, benchmark output
docs/                    install, firmware (BIOS.md, SECURE-BOOT.md), architecture, build, troubleshooting, maintenance
```

Binaries and source are also covered by [`checksums.txt`](checksums.txt).

---

## Requirements

* GPU: RTX 3090 (`10de:2204`), single discrete GPU, no iGPU required
* Firmware: UEFI boot, CSM off, Fast Boot off, GPT disk, and **either**:
  * Secure Boot **off** (or *Other OS* key mode) for the stock-child pair in `efi/`; **or**
  * Secure Boot **on** (*Windows UEFI Mode* + *Custom* `sbctl` keys + child PE/COFF digest appended
    to BIOS `db`) for the `efi/sb-on/` pair — see
    [`docs/BIOS.md`](docs/BIOS.md) and [`docs/SECURE-BOOT.md`](docs/SECURE-BOOT.md).
* A free 1 GiB (minimum ~900 MiB) on the internal disk, formatted FAT32, GPT type *EFI System*
* GRUB (or any loader that can chainload an EFI application) already working
* Windows with BitLocker **off** on the volumes involved, and a recovery USB you have tested
* Upstream payload assets (they are NVIDIA binaries and are **not** in this repository):
  `booter_load_ga102.bin`, `gsp_boot_desc_ga102.bin`, `gsp_boot_ga102.bin`, `gsp_ga10x.bin`,
  `v67-ga102-610.43.03.bin` — see [`docs/INSTALL.md`](docs/INSTALL.md#2-payload-assets)

## Quick start

Either take the [release zip](https://github.com/g3org3yo/rtx3090-msi-ventus3x-internal-unlock/releases/latest)
and follow `START-HERE.txt`, or from a clone:

```powershell
# 1. create a 1 GiB FAT32 partition on the internal disk, label it GPUUNLOCK,
#    GPT type EFI System (see docs/INSTALL.md, step 1)

# 2. copy the five payload assets to <volume>:\RTX3090-UNLOCK\ASSETS\

# 3. deploy the two EFI binaries (elevated)
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action deploy

# 4. add the GRUB entries from tools\grub\custom.cfg and regenerate grub.cfg

# 5. full shutdown, boot the "RTX 3090 unlocked" entry

# 6. verify (elevated) and measure
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action dump
python tools\benchmark.py
```

Afterwards install the log-trim task so the 1 GiB volume never fills:

```powershell
powershell -ExecutionPolicy Bypass -File tools\install-trim-task.ps1 -RunNow
```

Full step-by-step: [`docs/INSTALL.md`](docs/INSTALL.md).

---

## Behaviour you must know

* **Sleep (S3) cancels the unlock.** Suspending and resuming loses the selectors. Reboot through
  the GRUB entry instead of sleeping.
* **The unlock happens on every boot**, before Windows starts. Boot the "stock" GRUB entry to
  start Windows untouched.
* **Nothing is flashed.** The state lives in GPU scheduling registers for the current boot only;
  a normal reboot returns the card to stock behaviour.
* **The wrapper is silent.** In headless mode it prints nothing; the only feedback is the log
  written to the payload volume.
* **One log per boot (~0.9 MB).** Without trimming, a 1 GiB volume fills after ~1100 boots and the
  wrapper then skips the unlock (`EFI_VOLUME_FULL`). The trim task keeps the newest 5.
* **Secure Boot**: two validated paths exist:
  1. `efi/` (Secure Boot **off**): unsigned wrapper + stock child; refuses if `SecureBoot=1`.
  2. `efi/sb-on/` (Secure Boot **on**, validated 2026-12-14 and live-verified 2026-12-18 with
     `UEFISecureBootEnabled=1`, FP16 107.60 / BF16 108.19 / TF32 53.67 vs FP32 22.00 TFLOPS):
     GRUB and `AUTO.EFI` signed with a custom `sbctl` key enrolled alongside Microsoft certs in
     `db`, the child `UNLOCK-HEADLESS.EFI` left **unsigned** with its PE/COFF Authenticode digest
     appended via BIOS *Key Management → DB Management → Append*, and patch `0005` replacing the
     child's `SecureBoot=1` refusal with a log line. Microsoft-keys-only enforcement without custom
     keys is **not** supported. Full details: [`docs/BIOS.md`](docs/BIOS.md) and
     [`docs/SECURE-BOOT.md`](docs/SECURE-BOOT.md).

## Safety

* Payload volume is separate from the Windows ESP: the wrapper refuses to run when the payload
  volume *is* the Windows system volume. Do not "merge" them.
* Do not delete, shrink or reformat the 100 MiB Windows ESP, the C: partition, or the recovery
  partition.
* Keep a tested Windows rescue USB, and keep the stock GRUB entry.
* This is firmware-level work on a GPU. It can hang a boot or leave a black screen; the state it
  writes is not persistent, and a normal reboot restores stock behaviour, but treat it as
  experimental.

## Credits and licence

* Upstream unlock engine and build system: [windows-GPU-UNLOCK/Windows-GPU-UNLOCK](https://github.com/windows-GPU-UNLOCK/Windows-GPU-UNLOCK)
  (GPL-2.0), itself derived from [Zagitta/gpu-unlock](https://github.com/Zagitta/gpu-unlock).
* This repository only adds the internal-storage / GRUB integration and the debugging patches in
  [`patches/`](patches/).
* Code is GPL-2.0-only (see [`LICENSE`](LICENSE) and [`LICENSES/`](LICENSES)). NVIDIA firmware
  assets keep their own licence and are not redistributed here.
* No warranty. Use at your own risk.
