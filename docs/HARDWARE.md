# Reference hardware

Everything in `evidence/` was produced on this exact machine. Numbers on other hardware will
differ; the procedure should not.

## Machine

| Item | Value |
|---|---|
| Machine | ICARUSPC (`hostname`) |
| CPU | AMD Ryzen 7 5800X (8C/16T, AM4) |
| Board | ASUS TUF Gaming X570-Plus (Wi-Fi) — AMI Aptio UEFI, BIOS 5021 |
| GPU | MSI GeForce RTX 3090 Ventus 3X OC, 24 GB, `10de:2204`, subsystem `1462:3881` |
| VBIOS | `94.02.42.00.2f` |
| PCI address | `0000:0a:00.0` |
| iGPU | **none** — the 3090 is the only display adapter (single-RTX topology) |
| RAM | 4 × 8 GB DDR4-3600 (Corsair CMW16GX4M2Z3600C18) |
| OS | Windows 11 Pro, build `10.0.26300` |
| NVIDIA driver | 621.47 (KMD), CUDA UMD 13.5 |
| Disk layout | Disk 0 GPT: Windows ESP 100 MiB, C:, recovery, **GPUUNLOCK 1 GiB (payload)**, CachyOS |
| Display | ASUS VS247, DisplayPort directly on the GPU |

## Firmware settings

| Setting | Value | Why |
|---|---|---|
| CSM / Legacy | Disabled | the wrapper is a native UEFI application |
| Boot mode | UEFI only, GPT system disk | required by the existing Windows install |
| Fast Boot | Disabled | it skips the pre-boot path the wrapper needs |
| Secure Boot | **Disabled** (verified 2026-12-14) | the payload is unsigned; see [`BIOS.md`](BIOS.md) and [`SECURE-BOOT.md`](SECURE-BOOT.md) |
| Secure Boot keys | custom `sbctl` keyset enrolled (PK `CN=Platform Key`, KEK `CN=Key Exchange Key`, db `CN=Database Key`) + a `CachyOS EAC CA`, alongside Microsoft's certificates | left over from the earlier Linux Secure Boot setup; inert while Secure Boot is off |
| Above 4G decoding | not changed from firmware defaults | *not recorded* — not part of any claim here |
| Resizable BAR | not changed from firmware defaults | *not recorded* — `nvidia-smi` does not report it on this driver |

No clock, voltage, or power setting was changed for the unlock.

An earlier revision of this table said Secure Boot was *enabled*, with the custom keys, on the
recorded runs. That was wrong: the firmware currently reports Secure Boot **off**
(`Confirm-SecureBootUEFI` → `False`, `UEFISecureBootEnabled` → `0`, `msinfo32` → *Off*), and no
recorded boot captured a Secure-Boot-on state. The claim is withdrawn.

## Payload volume

| Property | Value |
|---|---|
| Label | `GPUUNLOCK` |
| Size | 1,149,239,296 B (1.07 GiB) |
| Filesystem | FAT32 |
| GPT type | EFI System (`c12a7328-f81f-11d2-ba4b-00a0c92000c933`) |
| Location | Disk 0, partition 3 |
| Volume GUID | `{4b37dd9d-ecf1-4f7e-8ffa-6723b3f8a182}` |
| In use | ~84.5 MB (5 assets 84,377,316 B + 2 EFI 113,664 B + one log) |

The Windows ESP (`{9d2bdab9-2e3b-4a6a-bbc7-33312719bada}`, FAT32 UUID `2057-6742`) was **not**
touched.

## Profile

The child was built for the exact-card profile `entryLatchedSs1Full`
(`LOCAL-220410de-38811462-de78e145`), derived from a cold-boot register capture of this card:

| Register | Stock cold value |
|---|---|
| chip (GFW boot) | `0xb72000a1` |
| PROM version | `0x8b8f` / `0x3ff` / `0x10` |
| memory strap | `0x6000` |
| SS0 | `0x70240130` |
| SS1 | `0x0` |
| WPR2_HI | `0x0` |
| **target SS0** | `0x88888888` |
| **target SS1** | `0x8` (`SS1policy=full`, `entry=0`) |

The same card in a different machine will report the same chip/PROM values but different display
topology; the profile is card-keyed, the console handling is topology-keyed.

## What the topology forces

The reference machine has **no iGPU**. The upstream wrapper's default console-release path expects
an AMD integrated GPU to own the text console while the discrete card is released
(`amd && rtx && amd != rtx`, otherwise `EFI_UNSUPPORTED`). With a single RTX owning the only GOP,
the build must use `GU_SINGLE_RTX_CONSOLE`, which is why the prebuilt binaries in `efi/` are
headless single-console builds. See [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md).
