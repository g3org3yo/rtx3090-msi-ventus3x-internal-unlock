# Installation — step by step

Everything below is reversible except step 1 (creating the partition). Read the whole page once
before typing anything.

Notation: `X:` is the 1 GiB payload volume you are about to create. It normally has **no drive
letter** — the tools assign one temporarily and remove it again.

---

## 0. Pre-flight

| Check | Command / action | Expected |
|---|---|---|
| Single discrete GPU | `wmic path win32_VideoController get name` | only the target GPU |
| UEFI + GPT | `Get-Disk` | `Partition Style: GPT` |
| CSM / Fast Boot | firmware setup | both **off** |
| Secure Boot | `Confirm-SecureBootUEFI` | `False` — the payload is unsigned; see [`SECURE-BOOT.md`](SECURE-BOOT.md) |
| BitLocker off | `manage-bde -status` | all volumes `Fully Decrypted` |
| Rescue USB | boot it once | Windows recovery reachable |
| Free space | `Get-Partition` on the system disk | ≥ 1 GiB unallocated *or* creatable |

Never resize the 100 MiB Windows ESP, the C: partition, or the recovery partition to make room.
Shrink a data partition instead, or use free space that already exists.

## 1. Create the payload partition

1 GiB, FAT32, GPT type *EFI System* (`c12a7328-f81f-11d2-ba4b-00a0c92000c933`). The type matters:
firmware and GRUB treat it as a normal ESP, and it keeps Windows from offering to format it.

```powershell
# elevated PowerShell - adjust the disk number, then verify before typing `create`
diskpart
  select disk 0
  list partition
  create partition primary size=1024
  format fs=fat32 quick label=GPUUNLOCK
  set id=c12a7328-f81f-11d2-ba4b-00a0c92000c933
  assign letter=U
  exit
```

Verify:

```powershell
Get-Volume -FileSystemLabel GPUUNLOCK | Format-List FileSystemLabel, FileSystem, Size, DriveLetter
# FAT32, Size ~1,149,239,296, DriveLetter empty after you remove it
```

Notes:

* The payload volume **must not** be the Windows system volume. The wrapper compares the volume it
  was loaded from with the volume Windows lives on and refuses to run if they are the same
  (`COMPROMISED_DATA`).
* 900 MiB works, 1 GiB is comfortable. Do not go above 2 GiB — FAT32 is fine, but nothing needs it.

## 2. Payload assets

Five NVIDIA binaries are required. They are **not** redistributed in this repository; take them from
the upstream Windows-GPU-UNLOCK payload (release archive or your own capture), verify the hashes,
and copy them to `X:\RTX3090-UNLOCK\ASSETS\`:

| File | Bytes | SHA-256 |
|---|---|---|
| `booter_load_ga102.bin` | 61,256 | `056cbc064a888f80717726c54d7f64fcd68044d123870c95a74f37f4975dcaa4` |
| `gsp_boot_desc_ga102.bin` | 84 | `cc5a3fc1f4c47f2fe107b1b68f0176d8a448e6dec84b575e5560ccef5262bf15` |
| `gsp_boot_ga102.bin` | 24,576 | `3df651acb174fd5f5561a1996965b192f50c5d763168446ed0d4ead19d895768` |
| `gsp_ga10x.bin` | 84,277,400 | `572373620a37418f24dc16b5031c39338778c3257e48e8408de9a57291b24f3a` |
| `v67-ga102-610.43.03.bin` | 64,000 | `2a0aa1f86d0b6afff5214d641d87d46dc98ef06ed908ff05d0ddbad5ffb7e197` |

```powershell
New-Item -ItemType Directory -Force -Path U:\RTX3090-UNLOCK\ASSETS | Out-Null
Copy-Item .\assets\*.bin U:\RTX3090-UNLOCK\ASSETS\
Get-FileHash U:\RTX3090-UNLOCK\ASSETS\*.bin -Algorithm SHA256 | Format-Table -AutoSize
```

The wrapper verifies all five at boot and aborts the transaction on any mismatch.

## 3. Deploy the two EFI binaries

```powershell
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action deploy
```

It copies `efi\AUTO.EFI` → `X:\EFI\WindowsGPUUnlock\AUTO.EFI` and `efi\UNLOCK-HEADLESS.EFI` →
`X:\EFI\WindowsGPUUnlock\UNLOCK-HEADLESS.EFI`, then re-hashes both and aborts on mismatch.

The result must be exactly:

```
X:\EFI\WindowsGPUUnlock\AUTO.EFI              44,032 B
X:\EFI\WindowsGPUUnlock\UNLOCK-HEADLESS.EFI   69,632 B
```

Both files are a matched pair: the wrapper holds the child's size and SHA-256 and refuses to load a
different one (`EFI_CRC_ERROR`). Do not mix binaries from different builds.

## 4. GRUB entries

Copy [`tools/grub/custom.cfg`](../tools/grub/custom.cfg) into the GRUB configuration of the Linux
install on the same machine, replacing the two placeholders.

Find the two UUIDs:

```bash
sudo blkid | grep -Ei 'gpuunlock|efi'
# /dev/nvme0n1p4: LABEL="GPUUNLOCK" UUID="1A2B-3C4D" TYPE="vfat"
# /dev/nvme0n1p1: LABEL="SYSTEM"    UUID="2057-6742" TYPE="vfat"
```

* `WINDOWS-ESP-UUID` → the Windows system partition (the stock entry).
* The unlocked entry uses `search --file /EFI/WindowsGPUUnlock/AUTO.EFI`, so it needs no UUID.

Install:

```bash
sudo cp tools/grub/custom.cfg /etc/grub.d/40_custom
sudo chmod +x /etc/grub.d/40_custom
sudo update-grub                       # Debian/Ubuntu
sudo grub-mkconfig -o /boot/grub/grub.cfg   # Arch/CachyOS
```

Check that both entries appear in the menu, and **test the stock entry first**. If the stock entry
boots Windows normally, your GRUB setup is sound and any later problem belongs to the unlock, not
to the boot loader.

## 5. First unlocked boot

* Use **shut down**, not restart. A warm restart can leave the GPU in a state the wrapper rejects.
* Pick *Windows 11 - RTX 3090 unlocked*.
* The screen shows nothing new: the wrapper is headless, then `bootmgfw.efi` starts Windows.
* Escape pressed within the first three seconds of the wrapper aborts the transaction.

If Windows starts: the unlock either worked or was skipped — go to step 6.
If the screen stays black or the machine resets: read the volume from step 6 anyway; the wrapper
writes its log before the transaction, so the cause is almost always already on disk.

## 6. Verify

```powershell
# elevated: lists every file, hashes, free space, newest log tail and REPORT summary
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action dump
```

Success criteria:

1. A new `X:\RTX3090-UNLOCK\HLSnnnnnn.TXT` exists with `console-prepare-preflight`, `full-preparation-result`,
   `original-unlock-return` and `verify-complete` all `status=0x0000000000000000`.
2. `X:\RTX3090-UNLOCK\AUTO*\REPORT.TXT` exists and ends with
   `FINAL status=0 stage=transaction attempted=1 driver_release=0 clean=1`.
3. `python tools\benchmark.py` reports roughly **111 TFLOPS FP16** instead of ~60.

Any other value: [`TROUBLESHOOTING.md`](TROUBLESHOOTING.md).

## 7. Keep the volume clean

```powershell
powershell -ExecutionPolicy Bypass -File tools\install-trim-task.ps1 -RunNow
```

Registers `GPU Unlock Log Trim` (SYSTEM, at system start) which keeps the newest 5 logs and 3 report
folders. Without it the volume fills after ~1100 boots and the wrapper starts failing with
`EFI_VOLUME_FULL`.

## Secure Boot

The recorded runs had Secure Boot **disabled**. The payload is unsigned, so it boots only when the
firmware is not verifying signatures. Full inventory of what is in the firmware's PK / KEK / db / dbx
on the reference machine, and the two possible postures, are in [`SECURE-BOOT.md`](SECURE-BOOT.md);
the rest of the firmware configuration is in [`BIOS.md`](BIOS.md).

An earlier revision of this page said the reference machine ran with Secure Boot *enabled* and
custom `sbctl` keys, and that the unsigned wrapper loaded anyway. That was wrong and is withdrawn:
`Confirm-SecureBootUEFI` returns `False` and `UEFISecureBootEnabled` is `0` on that machine. The
custom keys exist (PK `CN=Platform Key`, KEK `CN=Key Exchange Key`, db `CN=Database Key` + a CachyOS
CA), but they are inert while Secure Boot is off.

What is **not** validated:

* Secure Boot **enabled** with these keys, with every link signed (GRUB, `AUTO.EFI`). A re-test is
  planned on the reference machine after an earlier attempt reportedly failed; no state from that
  attempt was captured, so it is not evidence in either direction.
* Microsoft-keys-only enforcement (standard Windows Secure Boot). The firmware will almost
  certainly refuse the unsigned `AUTO.EFI`.
* Re-signing `AUTO.EFI` with your own keys. It is a PE/COFF EFI application, so signing it with
  `sbctl sign` or `sbsign` should work, but it changes the file the wrapper's child contract does
  not cover (only the child is hash-pinned), so a signed wrapper is fine in principle — untested.
* Vanguard / anti-cheat with Secure Boot **off**. Not tested here.

If you need Secure Boot on — Vanguard or an enterprise policy may require it — enroll your own keys
and sign every link instead of disabling it; the sketch and its open questions are in
[`SECURE-BOOT.md`](SECURE-BOOT.md).

## Rollback

* Boot the **stock** GRUB entry: Windows starts untouched, no unlock.
* Or remove the two GRUB entries and delete `X:\EFI\WindowsGPUUnlock\` — the partition can then be
  reused or deleted.
* Nothing in the GPU is permanently modified: the selectors live for the current boot only.
