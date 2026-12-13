# Secure Boot and the enrolled keys

This page is the authoritative record of what is in the firmware's Secure Boot databases on the
reference machine, and of the two ways this unlock can coexist with Secure Boot. Read
[`BIOS.md`](BIOS.md) first for the rest of the firmware configuration.

## Status (verified 2026-12-14)

**Secure Boot is disabled.** `Confirm-SecureBootUEFI` → `False`,
`UEFISecureBootEnabled` → `0`, `msinfo32` → *Secure Boot State: Off*. None of the keys below are
enforced during the recorded boots, and an earlier revision of this repository wrongly claimed they
were — that statement is withdrawn.

The keys themselves are still enrolled (the firmware is **not** in Setup Mode).

## What is enrolled

Dumped with `Get-SecureBootUEFI PK|KEK|db|dbx` and parsed certificate by certificate
(`tools\sb-state.ps1` reproduces this).

| Variable | Bytes | Contents |
|---|---|---|
| `PK` | 1,255 | one X.509, `CN=Platform Key` — a **custom** key, not the AMI/ASUS factory PK |
| `KEK` | 4,328 | `CN=Key Exchange Key`, Microsoft Corporation KEK CA 2011, Microsoft Corporation KEK 2K CA 2023 |
| `db` | 11,512 | eight certificates: two `CN=Database Key` (the sbctl signing key, enrolled twice), Microsoft UEFI CA 2011, Microsoft Windows Production PCA 2011, Microsoft Option ROM UEFI CA 2023, Microsoft UEFI CA 2023, Windows UEFI CA 2023, and `O=CachyOS, CN=CachyOS EAC CA` |
| `dbx` | 13,996 | Microsoft revocation list, SHA-256 entries only (no certificates) |

The `Platform Key` / `Key Exchange Key` / `Database Key` subjects are the naming `sbctl` gives to the
key set it generates, so the enrolled material is an **sbctl keyset** created by the earlier CachyOS
installation on this machine, with the CachyOS CA added to `db`. Keeping the Microsoft certificates
in `db` is what lets Windows Boot Manager keep starting under Secure Boot.

The private keys are not in this repository and are not published: on the Linux install they are the
files in `/var/lib/sbctl/keys/` (`PK/PK.key`, `KEK/KEK.key`, `db/db.key` and their `.pem`
certificates). Treat them as machine secrets — anyone holding them can sign code that this firmware
will accept.

## The two supported postures

### A. Secure Boot disabled — what was actually run

Nothing is signature-checked, so the unsigned `AUTO.EFI` and the unsigned child are fine as shipped.
This is the validated configuration: two recorded unlocked boots, benchmarks and logs in this
repository.

Cost: anything that insists on Secure Boot (some anti-cheat, some enterprise policies) will refuse to
run, and you should not rely on Secure Boot for boot-chain integrity while it is off. Vanguard with
Secure Boot disabled has **not** been tested here.

### B. Secure Boot enabled with your own keys — **not tested here**

Everything in the chain would have to be signed with a key the firmware trusts:

| Link | Signature |
|---|---|
| firmware → GRUB | GRUB must be signed (`sbctl sign`/`sbsign`) and its certificate in `db` |
| GRUB → `AUTO.EFI` | `AUTO.EFI` must be signed too, unless the firmware is left out of the path |
| `AUTO.EFI` → child | the child is not loaded by the firmware; it is hash-pinned in `child-contract.h`, so signing it is not required |
| → Windows Boot Manager | Microsoft's certificate must stay in `db` (do not wipe `db`) |

Sketch on the Linux side (verify against `sbctl --help` on your distribution):

```bash
sudo sbctl status                      # firmware mode, whether enrolled, which files are signed
sudo sbctl create-keys                 # only if you have no key set yet
sudo sbctl enroll-keys --microsoft     # keep Microsoft certs so Windows still boots
sudo sbctl sign -s /boot/efi/EFI/BOOT/BOOTX64.EFI
sudo sbctl sign -s /boot/efi/EFI/*/grubx64.efi
# sign the payload wrapper too, on a copy you then deploy:
sbsign --key /var/lib/sbctl/keys/db/db.key --cert /var/lib/sbctl/keys/db/db.pem \
       --output AUTO.signed.EFI AUTO.EFI
sbverify --cert /var/lib/sbctl/keys/db/db.pem AUTO.signed.EFI
```

Open questions this repository does **not** answer:

* whether the firmware accepts a signed `AUTO.EFI` (it is a PE/COFF application, so it should, but it
  is untested here);
* whether signing `AUTO.EFI` changes anything the wrapper checks — the wrapper's own bytes are not
  covered by the child contract, only the child is, so re-signing the wrapper should be harmless;
* whether Vanguard or other anti-cheat is satisfied by an sbctl-signed chain on this firmware.

A re-test of Secure Boot *enabled* with these keys is planned on the reference machine; this page
will be updated with the result and the exact error if it fails. Until then treat posture B as
unvalidated.

## Rollback to factory keys

* ASUS firmware: *Security → Secure Boot → Key Management → Restore Factory Keys*, then re-enable
  Secure Boot. This discards the sbctl keyset from the firmware (the key files on the Linux install
  stay where they are).
* To get the firmware back into Setup Mode: *Key Management → Delete PK*.
* Anything that touches `PK` may invalidate a BitLocker protector. Keep the recovery key at hand;
  this machine runs with BitLocker off.
