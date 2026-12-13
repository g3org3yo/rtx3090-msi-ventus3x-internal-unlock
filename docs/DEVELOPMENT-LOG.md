# Development log — how this port was made

A chronological record of the work that produced `efi/`. It exists because every failure here was
opaque at the time and obvious afterwards: four independent problems, each producing a different
wrong-looking symptom. All of it happened in one evening on 2026-12-13.

Starting point: an **USB** build of the upstream unlock that already worked on this machine
(boot the stick, the stick unlocks, Windows starts). Goal: the same thing with no stick.

## Step 1 — put the payload on internal storage

Created a 1 GiB FAT32 partition on the system disk (GPT type EFI System, label `GPUUNLOCK`), copied
the five payload assets into `\RTX3090-UNLOCK\ASSETS\`, deployed the EFI binaries, and added two GRUB
entries (unlocked + stock).

The first wall was structural: the upstream wrapper compares the volume it was loaded from with the
volume Windows boots from and refuses to run when they are equal (`EFI_COMPROMISED_DATA`). So the
payload cannot live on the Windows ESP, and a dedicated partition is not a preference — it is
required. That decision shaped everything after it.

## Step 2 — bug #1: the machine profile was not compiled in

Symptom: Windows started normally, no unlock, and the pre-boot log looked healthy until the cold
check.

The cold check compares live registers against constants baked into the binary. The build had been
made with the *generic* profile while the machine is an exact-card profile, so the constants in the
binary (`0xf5000000`) did not match the card, and the check rejected it before any transaction.
Found by disassembling the wrapper and looking at the comparison:

```
cmpl $0xf5000000, ...        ← not this card's value
```

Fix: pass `-DGU_PROFILE_LOCAL` to the wrapper build (`patches/0001`). Rebuilt, deployed, cold boot —
the cold check now passed, and the next failure appeared further down.

## Step 3 — bug #2: the console branch assumed an iGPU

Symptom: on-screen `HANDOFF STOPPED`; the log ended with

```
console-prepare-preflight status=0x8000000000000003     (EFI_UNSUPPORTED)
```

Reading `prepare-console.c` explained it. The default (non-single-console) path requires an AMD GOP
**and** an RTX GOP:

```c
if (s != EFI_SUCCESS || !amd || !rtx || amd == rtx) return EFI_UNSUPPORTED;
```

This board has no integrated graphics, so there is no second GOP and the comparison can never pass.
The build must select the single-console branch instead:
`-DGU_HEADLESS_RESEARCH -DGU_SINGLE_RTX_CONSOLE` (`patches/0002`, `patches/0004`).

Getting there required diagnostics. Console preparation had no instrumentation, so six one-line
records were added (`GuDiagRecord`): `disp-gop-count`, `disp-route`, `disp-no-route`, `disp-pcifor`,
`disp-single-mode`, `disp-flags`. That turned "HANDOFF STOPPED" into "how many GOP handles exist and
which branch ran". The instrumentation had to be self-contained — a plain `extern` broke the host
test suite, so it is declared under `GU_DIAG_OWNER` with a NULL default.

The decisive check: after rebuilding, does the binary *contain* `disp-single-mode` and `disp-flags`?
If those strings are absent, the flag did not reach the compile line. It was absent on the first
attempt — which is how the missing flag was caught rather than guessed.

## Step 4 — bug #3: the wrapper wanted a child that did not exist

Symptom: preparation now passed (`console-prepare-preflight=0x0`), but the run stopped at the child
load.

`handoff.c` opens exactly one name per build mode:

| Build | Child name |
|---|---|
| headless | `\EFI\WindowsGPUUnlock\UNLOCK-HEADLESS.EFI` |
| automatic | `\EFI\WindowsGPUUnlock\UNLOCK-AUTO.EFI` |
| plain | `\EFI\WindowsGPUUnlock\UNLOCK.EFI` |

The volume contained `UNLOCK-AUTO.EFI` — the previous, non-headless build's child. The wrapper asked
for `UNLOCK-HEADLESS.EFI`, which did not exist, so `LoadUnlock` returned `EFI_NOT_FOUND`.

Fix: build the internal headless child:

```powershell
build.ps1 -ExperimentalUnlock -StockProfile entryLatchedSs1Full `
          -InternalBoot -AutomaticBoot -HeadlessResearch `
          -HardwareProfile local -AllowLocalInternal
```

The last flag needed a small change of its own (`patches/0004`): the `local` profile was restricted
to the headless **USB** write path, so the build script threw a policy error for an internal child.
Rather than relaxing the policy, an explicit named override was added — only
`-HardwareProfile local -InternalBoot` may use it.

## Step 5 — bug #4: the contract still pointed at the USB child

Symptom: with the correct child in place, the load still failed, this time on the hash gate.

The wrapper embeds the child's size and SHA-256 (compiled from `build/headless/child-contract.h`)
and refuses anything else:

```c
if (metadata.info.FileSize != GU_UNLOCK_BYTES) s = EFI_BAD_BUFFER_SIZE;
…
if (!GuHashMatches(data, GU_UNLOCK_BYTES, GU_UNLOCK_SHA256)) s = EFI_CRC_ERROR;
```

The contract on disk described the **USB** child (69,632 B, `d0b7fb88…`). The internal child has the
same size but a different hash (`c5dcbf01…`), because the media initializer and log volume differ.
Same size, different binary — the most deceptive variant of this class of bug, since a size-only check
would have passed.

Fix: regenerate the headless contract from the internal child, then rebuild the wrapper so it embeds
the new pair. Order is fixed: **child → contract → wrapper** (`patches/0003`).

## Step 6 — success

Cold boot through the GRUB entry: Windows started, and the evidence was on the volume.

`HLS000000.TXT` — every stage `0x0`:

```
disp-gop-count status=0x0000000000000001
disp-single-mode status=0x0000000000000001
console-prepare-preflight status=0x0000000000000000
full-preparation-result status=0x0000000000000000
original-unlock-return status=0x0000000000000000
verify-complete status=0x0000000000000000
```

`AUTO000000\REPORT.TXT` — the actual transaction:

```
entry selectors: latched_once=1 SS0=0x70240130 SS1=0 SS0target=0x88888888 SS1policy=full SS1target=0x8
pre-FLR selectors: ss0=0x88888888 expected=0x88888888 ss1=0x8 expected=0x8
PCIe FLR returned: result=0
post-FLR SEC2 reset released, GSP halted, BME=0 pending=0 WPR2=1ffffe00:00000000 SS0=88888888 SS1=00000008
transaction result=0 containment=0 started=1 quiesced=1 fault=0 retained=0 maps=0 FLR=1
FINAL status=0 stage=transaction attempted=1 driver_release=0 clean=1
```

Then the measurement that matters: FP16 GEMM 111.49 TFLOPS against 60.38 stock — 1.85×, with FP32
unchanged at 22.38.

## Step 7 — housekeeping

* The 1 GiB volume accumulates one ~0.9 MB log per boot. At that rate it fills after roughly 1100
  boots, and a full volume makes the wrapper skip the unlock (`EFI_VOLUME_FULL`) — a silent,
  confusing failure weeks later. A SYSTEM startup task now keeps the newest 5 logs
  (`tools/trim-logs.ps1`), tested by creating 8 synthetic logs and watching it reduce them to 5.
* Stale artefacts removed from the volume (the old `UNLOCK-AUTO.EFI` child, six failed-attempt logs),
  keeping only the payload, one successful log and its report.
* Benchmarked, documented, and packaged here.

## What actually took the time

Not the unlock itself — the USB build did that on the first try. The time went into four build-mode
mismatches, each invisible from the outside:

1. profile not compiled in → wrong constants in the cold check;
2. console branch for an iGPU that does not exist;
3. child name mismatch between build modes;
4. contract describing a different child of identical size.

Every one of them produces a *working* binary that fails at boot with a status code, no console
output, and no diagnostic trail. The instrumentation added in `patches/0002` is what made the
difference between guessing and knowing: the `disp-*` records and the "does the string exist in the
binary?" check are cheap, and they turn an opaque `EFI_UNSUPPORTED` into a precise answer.

If you are porting this to another machine, do those two things first: build with your own profile,
and verify the branch strings are in the binary before you ever boot it.

## Correction — 2026-12-14

The docs said the recorded runs had firmware Secure Boot **enabled**, key mode *Other OS*, custom
`sbctl` keys, signed GRUB. That was wrong and it is withdrawn.

What the machine reported when it was actually measured:

| Check | Result |
|---|---|
| `Confirm-SecureBootUEFI` (admin) | `False` |
| `HKLM\SYSTEM\CurrentControlSet\Control\SecureBoot\State\UEFISecureBootEnabled` | `0` |
| `msinfo32` | *Secure Boot State: Off*, *BIOS Mode: UEFI* |

So the keys exist and were enrolled — `sbctl create-keys` and `sbctl enroll-keys --microsoft`, run
from the Linux install, which is the whole procedure — but with Secure Boot off they verify nothing.
The payload is unsigned, and it has never been shown to boot with Secure Boot on.

Two further things this pass corrected:

* The child is loaded by the wrapper through `BootServices->LoadImage` (`src/boot/handoff.c:217`), so
  under Secure Boot the firmware would verify it too — the old table claimed the firmware never sees
  it. It also cannot simply be signed: `handoff.c:209` compares it against `GU_UNLOCK_SHA256` and
  fails with `EFI_CRC_ERROR`. It would have to be hash-enrolled in `db`.
* The wrapper does not read Secure Boot state, but the **child does**, and that is what closes the
  question: it reads the UEFI variable `SecureBoot` first and returns `EFI_SECURITY_VIOLATION` when it
  is `1` — `FINAL status=0x800000000000001a stage=secure-boot attempted=0`, in
  `RTX3090-UNLOCK/AUTO00000{1,2}/REPORT.TXT`. My first grep over `src/` found nothing because the
  child's C source is not in this repository, only the wrapper's — the wide string `SecureBoot` is
  in the binary. So the payload refuses Secure Boot by design, and no amount of signing or hash
  enrolment changes that.

Firmware settings, the verification commands, the keyset and both postures are now in
[`BIOS.md`](BIOS.md) and [`SECURE-BOOT.md`](SECURE-BOOT.md); `tools/sb-state.ps1` reproduces the
measurement on any machine.

## Step 8 — a second build that does not refuse (2026-12-14)

The correction above answers *why* it refused, and the answer is one `if` in `app.c`, not a firmware
rule. So the same tree can be rebuilt with that gate turned into evidence.

The order matters: **reproduce first, then change**. The stock tree was rebuilt with the documented
command and produced `c5dcbf01…`, 69.632 bytes — the shipped child, byte for byte. That is what makes
the patched build credible: same sources, same clang 23.1.7, same profile, one intended difference.

Two things had to be handled honestly rather than worked around:

* `build.ps1 -HardwareProfile local` verifies the host-test evidence against a digest of every build
  input, so editing `app.c` invalidates it and the build stops with *"Build input path/hash changed
  after tests"*. The suite was re-run instead of the guard being bypassed — 22/22 jobs pass with the
  patched child, including the two headless ones.
* `handoff.c` does not compile for a non-USB wrapper under `-Werror`: `ReleaseStarted` is written in
  `FullRelease()` but only read inside `#if defined(GU_USB_MEDIA)`. The fix is one reference to it,
  not a suppressed warning (`patches/0006`).

Result: `efi/sb-on/` — child `329bd0b6…`, wrapper `cc8f4d70…` (pin verified inside the binary). Not
deployed, not signed, not enrolled, and not booted: it is a built artifact with a documented deploy
order in [`SECURE-BOOT.md`](SECURE-BOOT.md#path-b--a-child-that-does-not-gate-on-secure-boot). Until
it is booted once, the Secure-Boot-on configuration remains unvalidated — which is exactly why the
upstream gate existed.

## Step 9 — it boots with Secure Boot on (2026-12-14)

Signed wrapper, appended child digest, promoted, rebooted, and the payload ran the whole way:

```
secure-boot: SecureBoot=1 read=0 recorded, not enforced in this local build
CHECK stage=secure-boot status=0
ARMED: one transaction is starting.
FINAL status=0 stage=transaction attempted=1 driver_release=0 clean=1
```

`evidence/sb-on/AUTO000001-REPORT.TXT`, next to `evidence/sb-off/AUTO000004-REPORT.TXT` which is the
same payload dying at `stage=secure-boot attempted=0` when the child still had the gate. The two
files sitting side by side are the whole story of this step.

What closed it was not one thing but a chain, each link verified before trusting the next: the
wrapper signature (`CN=Database Key`, 2168-byte certificate table), the child's PE digest present in
`db` (which grew by exactly 76 bytes — one hash entry), and the wrapper's pin equal to the staged
child's raw SHA-256.
