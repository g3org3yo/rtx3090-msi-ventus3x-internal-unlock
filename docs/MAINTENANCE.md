# Maintenance

## Every boot

* One log file is written to the payload volume (`HLS<nnnnnn>.TXT`, ~0.9 MB). The trim task keeps the
  newest 5; without it the 1 GiB volume fills after roughly 1100 boots and the wrapper then skips the
  unlock with `EFI_VOLUME_FULL`.
* Never sleep (S3) or hibernate (S4) if you want to keep the unlock for the session — resume loses
  the selectors. Reboot through the GRUB entry instead.
* Boot the **stock** entry when you do not need the unlock (some anti-cheat setups, troubleshooting,
  driver installs).

## Monthly / after a driver update

```powershell
# 1. integrity of the deployed pair
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action verify

# 2. free space on the payload volume
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action dump

# 3. does the unlock still hold?
python tools\benchmark.py
```

A driver update does not touch the payload, but it does reset the GPU when the KMD loads. If the
benchmark drops to ~60 TFLOPS after an update, the unlock ran and was then undone — report it with
the newest `HLS` log; do not start changing partitions.

## After a Windows feature update

Windows updates can rewrite its own ESP and BCD. Your payload is on a **separate** volume, so it is
not affected — but the stock GRUB entry (which chainloads `bootmgfw.efi` from the Windows ESP) can
break if Windows relocated its boot files. Check both entries after a feature update:

1. stock entry boots Windows → GRUB setup intact;
2. unlocked entry → check for a new `HLS…TXT` and `REPORT.TXT`.

## Updating to a newer upstream build

1. Clone upstream, apply `patches/*.patch`, rebuild the child, regenerate the headless contract,
   rebuild the wrapper (see [`BUILD.md`](BUILD.md)).
2. Deploy the **pair** together. Never mix a new child with an old wrapper or vice versa — the size
   and SHA-256 gate is there precisely to reject that.
3. Update `checksums.txt` and `docs/HARDWARE.md` if the build changed.
4. Boot the stock entry first, then the unlocked one.

## Space budget

| Item | Size |
|---|---|
| 5 payload assets | 84,377,316 B |
| 2 EFI binaries | 113,664 B |
| Logs (steady state, 5 kept) | ~4.5 MB |
| Report (3 kept) | ~45 KB |
| **Total** | **~89 MB of 1,073 MB** |

## Backup

The payload volume is small and worth copying once it works:

```powershell
# elevated, with the volume temporarily assigned to U:
robocopy U:\ D:\backup-gpuunlock-esp\ /E /COPY:DAT
```

Keep, next to it: `checksums.txt`, the exact `efi/` pair you deployed, and the `REPORT.TXT` of a
known-good boot. Restoring is a plain file copy plus the GRUB entry.

The binaries themselves are reproducible from `src/` + `patches/` — the assets are the only part you
cannot rebuild, so back those up.

## Removing the unlock

1. Remove the two GRUB entries (or keep them; the stock one is harmless).
2. Delete `X:\EFI\WindowsGPUUnlock\` and `X:\RTX3090-UNLOCK\`.
3. Optionally delete the partition and give the space back.
4. Remove the trim task: `tools\install-trim-task.ps1 -Remove`.

Nothing outside the payload volume was modified: no VBIOS flash, no driver patching, no NVRAM
variables, no Windows ESP changes.

## Known limitations

* Unlock is per boot; S3/S4 loses it.
* Not validated with Microsoft-keys-only Secure Boot enforcement.
* Single-GPU topology only (this build); dual-GPU machines need the default console branch instead.
* One card profile (`entryLatchedSs1Full`, `10de:2204` / `1462:3881`). Other 3090s need their own
  cold-boot capture and profile.
