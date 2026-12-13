# Troubleshooting

## Where the truth is

| File | Written by | Contents |
|---|---|---|
| `X:\RTX3090-UNLOCK\HLS<nnnnnn>.TXT` | wrapper (headless) | every pre-boot event and its `EFI_STATUS` |
| `X:\RTX3090-UNLOCK\AUTO<nnnnnn>\REPORT.TXT` | transaction | register evidence, FLR, final status |
| `X:\RTX3090-UNLOCK\BOOT<nnnnnn>.TXT` | non-headless builds | same idea, different name |
| screen | — | **nothing**, in a headless build. Do not expect a message. |

`HLS` is written even when the boot fails later, and it is flushed after each line, so a hang after
`console-prepare` still leaves the events up to that point on disk. Read the file before changing
anything.

```powershell
powershell -ExecutionPolicy Bypass -File tools\gpu-volume.ps1 -Action dump
```

Each line is `event status=0x<16 hex>`. The wrapper writes the first free index; a boot that fails
before writing anything is a firmware/loader problem, not an unlock problem.

---

## Symptom → cause → fix

### `HANDOFF STOPPED` on screen (or a silent stop), log present

The wrapper ran, the child failed or was rejected. Read the last events in `HLS…TXT`.

| Last events | Status | Meaning | Fix |
|---|---|---|---|
| `console-prepare-preflight` | `0x8000000000000003` | `EFI_UNSUPPORTED` — the console graph does not match the compiled branch. Usually a machine **without iGPU** running the AMD+RTX branch | build with `-DGU_HEADLESS_RESEARCH -DGU_SINGLE_RTX_CONSOLE` |
| `disp-gop-count` only, never `disp-single-mode` | — | single-RTX branch not compiled in | same as above |
| `unlock-child-open` / nothing after start | `0x800000000000000e` | `EFI_NOT_FOUND` — child missing from the volume | deploy `UNLOCK-HEADLESS.EFI` (the wrapper asks for **this** name, not `UNLOCK-AUTO.EFI`) |
| child load | `0x8000000000000004` | `EFI_BAD_BUFFER_SIZE` — child size does not equal the compiled `GU_UNLOCK_BYTES` | rebuild child **and** regenerate the contract, then rebuild the wrapper |
| child load | `0x800000000000001b` | `EFI_CRC_ERROR` — size matches, SHA-256 does not | you mixed a USB child with an internal wrapper (or a stale child) — rebuild the pair |
| child load | `0x800000000000001f` | `EFI_COMPROMISED_DATA` — loaded image is not on the payload volume | payload volume is not the volume the wrapper was loaded from; check the GRUB entry path |
| `cold check` | non-zero | card is not in the expected stock state (driver already touched it, warm reboot, wrong profile) | full shutdown, cold boot; verify profile |
| `asset verified` missing / fails | — | one of the five payload assets is wrong or missing | re-copy assets, compare hashes (see INSTALL §2) |

### Windows boots but the card is stock

Check, in this order:

1. `REPORT.TXT` exists at all? No → the transaction never ran (see the row above).
2. `FINAL status=0`? No → the transaction failed; the report's last lines name the phase.
3. `FINAL status=0` but benchmark says ~60 TFLOPS → you resumed from sleep, or Windows was started
   by the **stock** entry, or a driver-level reset re-initialised the card.

### `EFI_VOLUME_FULL`

The payload volume is full: one log per boot, ~0.9 MB each. Delete old logs or install the trim task.

```powershell
powershell -ExecutionPolicy Bypass -File tools\install-trim-task.ps1 -RunNow
```

### Nothing on screen, no new log file

The wrapper never ran. This is a boot-loader problem, not an unlock problem:

* GRUB entry points to a path that does not exist (`search --file` fails, `root` unset);
* CSM enabled, or the disk is MBR;
* Secure Boot refusing the unsigned `AUTO.EFI` (typical with Microsoft-keys-only enforcement).

Test the **stock** entry. If stock boots, GRUB is fine and the problem is the payload path or
signature.

### Black screen after the unlock, Windows never starts

The wrapper released the display graph and then failed before `StartImage`. Reboot; if it repeats,
read `HLS…TXT` for the last event and report it — do not keep retrying, each attempt writes another
log.

### Unlock works, then dies after sleep / hibernate

Expected. S3/S4 re-initialises the GPU through the driver and the selectors are lost. Reboot through
the GRUB entry. There is no fix in this design; the upstream project documents the same limitation
for every boot-time unlock.

### Anti-cheat / Vanguard complains

This build is **unsigned** and the reference machine runs with Secure Boot **off**, so a product that
requires Secure Boot will refuse to start. That is not something this repository has solved.

To keep Secure Boot on you would have to own the key chain: enroll your own PK/KEK/db, keep
Microsoft's certificates so Windows still boots, and sign GRUB **and** `AUTO.EFI`. The reference
machine is in the opposite state — its custom `sbctl` keyset is enrolled but Secure Boot is disabled —
so the signed path is untested here. See [`SECURE-BOOT.md`](SECURE-BOOT.md) for the inventory, the
sketch, and the open questions; re-testing Secure Boot *enabled* on the reference machine is pending.

---

## Error code reference (`EFI_STATUS`)

| Code | Name | Typical source here |
|---|---|---|
| `0x8000000000000003` | `EFI_UNSUPPORTED` | console graph / branch mismatch |
| `0x8000000000000004` | `EFI_BAD_BUFFER_SIZE` | child size ≠ contract |
| `0x8000000000000007` | `EFI_DEVICE_ERROR` | log write failed |
| `0x8000000000000009` | `EFI_OUT_OF_RESOURCES` | could not allocate the child image |
| `0x800000000000000b` | `EFI_VOLUME_FULL` | payload volume full |
| `0x800000000000000e` | `EFI_NOT_FOUND` | child / asset / partition missing |
| `0x8000000000000015` | `EFI_ABORTED` | Esc cancellation, or deliberate stop |
| `0x800000000000001b` | `EFI_CRC_ERROR` | child SHA-256 mismatch |
| `0x800000000000001d` | `EFI_END_OF_FILE` | short read of the child |
| `0x800000000000001f` | `EFI_COMPROMISED_DATA` | payload/Windows volume confusion, device handle mismatch |

## Reporting a problem

Include: the last 40 lines of `HLS…TXT`, `REPORT.TXT` if present, the two hashes from
`tools\gpu-volume.ps1 -Action dump`, and the board/GPU/BIOS line from `docs/HARDWARE.md`. Device
paths, PCI addresses and GUIDs are fine to publish; Secure Boot key material and serials are not.
