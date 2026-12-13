# How it works

## Two binaries, one boot

The unlock is a **two-stage** design. Both stages run before Windows, in the same boot.

```
 firmware (UEFI, CSM off)
   └─ GRUB
        └─ chainloader /EFI/WindowsGPUUnlock/AUTO.EFI          ← stage 1: wrapper
             ├─ locate payload volume (label/partition), validate it is not the Windows volume
             ├─ find the GPU, take over / release the console graph
             ├─ load UNLOCK-HEADLESS.EFI into memory, verify size + SHA-256
             ├─ StartImage(child)                              ← stage 2: child
             │     ├─ cold register check (chip, PROM, memory strap)
             │     ├─ verify 5 payload assets
             │     ├─ write SS0/SS1 selectors, PCIe FLR, engine reset, SEC2 release
             │     └─ return EFI_STATUS to the wrapper
             ├─ verify release result, restore PCI command/masks
             └─ StartImage(bootmgfw.efi)                        ← Windows, unlocked
```

The child never boots Windows itself in the internal build; it returns to the wrapper, which does
the final `StartImage` of the Windows boot manager. That is why a failure in the child shows up as
`HANDOFF STOPPED` rather than a reset.

## Why the payload volume is separate

`handoff.c` compares the volume the wrapper was started from with the volume Windows boots from, and
aborts with `EFI_COMPROMISED_DATA` when they are the same. Two reasons:

* Windows owns its own ESP and rewrites it (BCD updates, recovery, updates). A payload there can be
  overwritten or made inconsistent mid-update.
* The wrapper needs write access to write its log, and it wants that isolated from the boot-critical
  partition.

So the payload gets its own FAT32 partition, GPT type *EFI System* so firmware and GRUB both treat it
as a normal ESP.

## Console handling — the part that decides whether it works at all

Before releasing the GPU, the wrapper must resolve the *display graph*: who owns the GOP, who serves
`SimpleTextOut`, and which display children belong to the discrete card. Upstream supports two
topologies:

| Topology | Console owner | Build |
|---|---|---|
| AMD iGPU + RTX | AMD GOP + AMI combo splitter | default (`GU_CONSOLE_AGGREGATE` and friends) |
| Single RTX only | the RTX GOP itself | `-DGU_SINGLE_RTX_CONSOLE` |

The default path requires an AMD GOP **and** an RTX GOP, and rejects everything else:

```c
/* prepare-console.c — non-single-console tail */
if (s != EFI_SUCCESS || !amd || !rtx || amd == rtx) return EFI_UNSUPPORTED;
```

On a board without an iGPU the display graph has exactly one GOP handle, so that comparison fails
and preparation returns `EFI_UNSUPPORTED`
(`console-prepare-preflight status=0x8000000000000003`). This is the single most common reason a
correctly-built payload silently refuses to unlock on a desktop without integrated graphics.

Two related details:

* `GU_SINGLE_RTX_CONSOLE` is guarded: it is only legal together with `GU_HEADLESS_RESEARCH`. The
  console-release model assumes the firmware can keep a console on another adapter; with a single
  adapter the wrapper must not talk to the console at all.
* Headless means *zero console calls*: no `OutputString`, no mode changes, no `SetMode`. The screen
  shows whatever the firmware last drew until `bootmgfw.efi` takes over. All feedback goes to the
  log file.

The prebuilt `efi/` binaries are headless single-console builds. That is deliberate and is why they
behave silently on every machine, with or without an iGPU.

## The child contract

`AUTO.EFI` does not trust whatever `UNLOCK-HEADLESS.EFI` it finds. It embeds the child's exact size
and SHA-256 (generated into `build/headless/child-contract.h` at build time) and checks both before
loading it:

```c
#define GU_UNLOCK_SHA256 "c5dcbf01…2655fc16"
#define GU_UNLOCK_BYTES 69632
```

Consequences:

* A child from a different build is rejected (`EFI_CRC_ERROR`) — that is the whole point.
* **Rebuilding the child requires rebuilding the wrapper.** If you change the child at all, regenerate
  the contract header and rebuild, otherwise you ship a pair that cannot work.
* A *USB* child and an *internal* child are different binaries even when their sizes match, because
  the media initializer and log volume differ. Mixing them produces the same `EFI_CRC_ERROR`.

## Assets and gates

Before touching the GPU the child verifies, in order:

1. **Cold register state** — chip (`0xb72000a1`), PROM versions, memory strap, SS0/SS1 must match the
   captured profile for this exact card.
2. **Five payload assets** — each hashed against the values baked into the profile
   (`booter_load_ga102.bin`, `gsp_boot_desc_ga102.bin`, `gsp_boot_ga102.bin`, `gsp_ga10x.bin`,
   `v67-ga102-610.43.03.bin`). Any mismatch aborts.
3. **WPR2 state, firmware watchdog** — WPR2 is captured in the cold/containment checks
   (`pre-release-cold-wpr2-hi`), and the wrapper disables the firmware watchdog
   (`SetWatchdogTimer(0,0,0,NULL)`) before handoff. The wrapper itself never consults Secure Boot
   state; the **child** does, and it refuses to run when Secure Boot is on (see below).
4. **BME containment** — bus-mastering is disabled on the PCI command register and verified off
   before reset, so no in-flight DMA can touch memory being rewritten.

Any failure writes the reason to the log and returns without changing scheduling state.

## Secure Boot: the child refuses on purpose

The child (`UNLOCK-HEADLESS.EFI`) reads the UEFI variable `SecureBoot` as its very first gate, before
any other check, and when it reads `1` it returns `EFI_SECURITY_VIOLATION` without touching the card:

```
CHECK stage=secure-boot status=0x800000000000001a
FINAL status=0x800000000000001a stage=secure-boot attempted=0 driver_release=0 clean=1
```

(`attempted=0` — no transaction was ever started.) Two independent confirmations: those lines are in
`RTX3090-UNLOCK/AUTO000001/REPORT.TXT` and `AUTO000002/REPORT.TXT` from the two Secure-Boot-on boots,
and the wide string `SecureBoot` is present in the child binary while the word appears nowhere in the
wrapper sources.

So on this payload Secure Boot is not a trust problem that hashes can solve — it is a deliberate
refusal in the code. Making it run with Secure Boot on means patching that gate and rebuilding the
chain (new child → new `GU_UNLOCK_SHA256` → rebuilt wrapper), which is a research change, not a
configuration one.

## The transaction

From `evidence/REPORT.TXT`, in order:

| Phase | What it proves |
|---|---|
| `cold expected / cold observed` | the card is in the exact stock state the profile was captured in |
| `entry selectors: latched_once=1` | the entry-latched path ran once, not twice |
| `pre-FLR selectors: ss0=0x88888888 … ss1=0x8` | the target values were written before reset |
| `PCIe FLR begin / returned: result=0` | a real function-level reset occurred, not a driver poke |
| `post-FLR GFW result: error=0` | the firmware came back healthy after reset |
| `engine reset assert / propagation / release` | engine quiesced and released deterministically |
| `post-FLR … SS0=88888888 SS1=00000008` | **the selectors survived the reset** — this is the unlock |
| `transaction result=0 … FLR=1` | complete, contained, no fault |
| `FINAL status=0 … clean=1` | nothing left half-done |

`SS0 = 0x88888888` opens the vGPU scheduling classes; `SS1 = 0x8` is the entry-latched secondary
selector that this card needs (`SS1policy=full`, `entry=0`).

## Handoff back to Windows

After the child returns success the wrapper:

1. re-reads the selectors and verifies them (a silent reset in between is caught here),
2. restores the PCI command register and the streaming/coherent masks it changed
   (`restore streaming mask: actual=0xffffffff expected=0xffffffff`),
3. closes its log, copies the transaction report into `AUTO<nnnnnn>\REPORT.TXT`,
4. `StartImage` on `\EFI\Microsoft\Boot\bootmgfw.efi` from the Windows ESP.

No reset is issued between the unlock and Windows starting. A warm restart afterwards behaves
differently from a cold boot, which is why the procedure says *shut down*.

## Logs

| Build | File |
|---|---|
| automatic / wrapper-visible transaction | `RTX3090-UNLOCK\BOOT<nnnnnn>.TXT` |
| headless wrapper (this repository) | `RTX3090-UNLOCK\HLS<nnnnnn>.TXT` |
| transaction report | `RTX3090-UNLOCK\AUTO<nnnnnn>\REPORT.TXT` |

Each line is `event status=0x<16 hex digits>`, where the value is an `EFI_STATUS` code. The writer
picks the first free index and never overwrites: `HLS000000.TXT`, `HLS000001.TXT`, … up to a
million. When the volume is full it returns `EFI_VOLUME_FULL` and the boot is skipped — hence the
trim task.

## What the wrapper does *not* do

* It does not flash a VBIOS. Nothing persistent is written.
* It does not modify the Windows driver or its signatures.
* It does not survive S3 sleep — resume re-initialises the GPU through the driver and the selectors
  are lost.
* It does not run from the Windows ESP, and it refuses to.
