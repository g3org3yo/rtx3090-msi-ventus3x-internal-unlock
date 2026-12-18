# Firmware configuration

Every value below was read back from the machine on **2026-12-14** with the Windows tools shown,
unless the row says otherwise. Anything not read back is marked *not recorded* — do not assume a
default for it.

> **Update (2026-12-14 / 2026-12-18):** The original `v1.0.0` runs had Secure Boot **Disabled**
> (table below). On 2026-12-14 (`v1.1.0`), the machine was switched to **Secure Boot Enabled**
> (*Windows UEFI Mode* + *Custom* `sbctl` keys + child PE/COFF digest appended to `db`) and
> validated with `efi/sb-on/` (`UEFISecureBootEnabled=1`, verified live again on 2026-12-18). See
> [`SECURE-BOOT.md`](SECURE-BOOT.md#path-b--a-child-that-does-not-gate-on-secure-boot).

| Setting | Value | How it was checked |
|---|---|---|
| Board / firmware | ASUS TUF GAMING X570-PLUS (WI-FI), AMI Aptio, BIOS **5021** (2024-09-29), AGESA ComboV2PI 1.2.0.B | `(Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion` → `5021` |
| Boot mode | **UEFI**, CSM/Legacy off, system disk GPT | `msinfo32` → *BIOS Mode: UEFI*; `Get-Disk` → `GPT` |
| Fast Boot (firmware) | **Disabled** | required by this design; not readable from Windows |
| **Secure Boot** | **Disabled** | `Confirm-SecureBootUEFI` → `False`; `HKLM\SYSTEM\CurrentControlSet\Control\SecureBoot\State\UEFISecureBootEnabled` → `0`; `msinfo32` → *Secure Boot State: Off* |
| Secure Boot key mode (ASUS *OS Type*) | *Other OS* | inferred: the firmware holds a non-Microsoft Platform Key, which the Windows UEFI mode default does not |
| Secure Boot keys | custom `sbctl` keyset enrolled, **inactive** while Secure Boot is off | [`SECURE-BOOT.md`](SECURE-BOOT.md) — created with two `sbctl` commands; no key material is published |
| Fast Startup (Windows) | **Off**, `HiberbootEnabled=0` | registry |
| BitLocker on C: | off (install requirement) | `manage-bde -status` (admin) |
| Above 4G decoding | *not recorded* | — |
| Resizable BAR | *not recorded* | `nvidia-smi -q` does not report it on this driver |
| PCIe link | Gen4 capable, x16, idle at Gen1 | `nvidia-smi --query-gpu=pcie.link.gen.max,pcie.link.width.max` |
| CPU / memory / clocks | no overclock, no undervolt, no PBO profile changed | contributor |
| VBIOS | `94.02.42.00.2f`, factory, never flashed | `nvidia-smi --query-gpu=vbios_version` |

## What this configuration means for the unlock

* **Secure Boot is off, so nothing verifies the payload.** The chain works because the firmware
  does not check GRUB or `AUTO.EFI` signatures. The earlier revision of this repository stated the
  opposite (Secure Boot *enabled* with custom keys, unsigned wrapper loading anyway). That claim
  was **wrong for the recorded boots** and is withdrawn — see
  [`SECURE-BOOT.md`](SECURE-BOOT.md) for the full, verified key inventory and for what a
  Secure-Boot-on setup would require.
* **The key material still exists.** PK, KEK and a `CachyOS` CA in `db` are the residue of an
  earlier Linux Secure Boot setup on this machine. They are enrolled, but with Secure Boot disabled
  they are inert.
* **CSM off and GPT are structural.** The wrapper is a native UEFI application; a Legacy/CSM boot
  or an MBR disk cannot load it at all.

## Verify your own machine

```powershell
# no admin needed
Confirm-SecureBootUEFI                       # True / False
msinfo32                                     # BIOS Mode, Secure Boot State
powershell -File tools\sb-state.ps1          # full dump: state + every enrolled certificate subject
```

`tools\sb-state.ps1` needs an elevated shell for `Get-SecureBootUEFI`; it only reads and prints.

## Changing these settings (ASUS AMI firmware of this generation)

Labels vary slightly between firmware versions; on 5021 they live under **Advanced Mode (F7)**:

| Change | Path |
|---|---|
| CSM off | *Boot → CSM (Compatibility Support Module) → Launch CSM: Disabled* |
| Fast Boot off | *Boot → Fast Boot: Disabled* |
| Secure Boot off/on | *Security → Secure Boot → Secure Boot: Disabled / Enabled* |
| Key mode | *Security → Secure Boot → OS Type: Other OS* (required to enroll your own keys) |
| Enroll / restore keys | *Security → Secure Boot → Key Management* |

Warnings:

* Enrolling or deleting a Platform Key can invalidate the BitLocker protector. Have the recovery key
  before you touch Secure Boot. This machine runs BitLocker off for exactly that reason.
* `Delete PK` puts the firmware into *Setup Mode*; Windows then reports Secure Boot as off until a
  new PK is enrolled.
* Nothing in this project requires changing Secure Boot. The recorded runs had it **off**.
