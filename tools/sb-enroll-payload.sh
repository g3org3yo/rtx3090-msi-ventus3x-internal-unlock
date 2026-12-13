#!/usr/bin/env bash
# Make the GPU-unlock payload trusted by YOUR OWN Secure Boot keys, then you can
# turn Secure Boot on in the firmware without the boot chain being refused.
#
# Run this from the Linux install that owns /var/lib/sbctl/keys (CachyOS here).
#   sudo ./tools/sb-enroll-payload.sh --dry-run     # default: show every step
#   sudo ./tools/sb-enroll-payload.sh --apply       # actually do it
#
# What it does, and why each part is what it is:
#   * GRUB  -> signed with your db key (`sbctl sign -s`, which also re-signs after updates)
#   * wrapper AUTO.EFI -> SHA-256 enrolled in db (no byte changes; signing works too)
#   * child UNLOCK-HEADLESS.EFI -> SHA-256 enrolled in db, and it MUST be the hash:
#     src/boot/handoff.c:209 compares it against GU_UNLOCK_SHA256 and fails with
#     EFI_CRC_ERROR if the bytes differ, so signing it would break the contract.
#
# Nothing here touches PK. db updates are authorised with KEK, which is why the
# KEK key files are used to sign the update, not the PK.

set -euo pipefail

APPLY=0
GPU_ESP="${GPU_ESP:-}"
EFI_ESP="${EFI_ESP:-/boot/efi}"
KEYS="${KEYS:-/var/lib/sbctl/keys}"

for arg in "$@"; do
    case "$arg" in
        --apply) APPLY=1 ;;
        --dry-run) APPLY=0 ;;
        --gpu-esp=*) GPU_ESP="${arg#*=}" ;;
        --efi-esp=*) EFI_ESP="${arg#*=}" ;;
        --keys=*) KEYS="${arg#*=}" ;;
        -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

say() { printf '%s\n' "$*"; }
run() {
    if [ "$APPLY" -eq 1 ]; then
        say "+ $*"
        "$@"
    else
        say "  would run: $*"
    fi
}

[ "$(id -u)" -eq 0 ] || { echo "run me with sudo" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1  (install: $2)" >&2; exit 1; }; }
need sbctl    "pacman -S sbctl"
need sbsign   "pacman -S sbsigntools"
need sbverify "pacman -S sbsigntools"
need hash-to-efi-sig-list "pacman -S efitools"

# --- locate the payload volume ------------------------------------------------
if [ -z "$GPU_ESP" ]; then
    GPU_ESP="$(findmnt -n -o TARGET -L GPUUNLOCK 2>/dev/null || true)"
fi
[ -n "$GPU_ESP" ] || { echo "no volume labelled GPUUNLOCK mounted; pass --gpu-esp=/run/media/..." >&2; exit 1; }

WRAPPER="$GPU_ESP/EFI/WindowsGPUUnlock/AUTO.EFI"
CHILD="$GPU_ESP/EFI/WindowsGPUUnlock/UNLOCK-HEADLESS.EFI"
[ -f "$WRAPPER" ] || { echo "not found: $WRAPPER" >&2; exit 1; }
[ -f "$CHILD" ]   || { echo "not found: $CHILD" >&2; exit 1; }

say "payload volume : $GPU_ESP"
say "GRUB ESP       : $EFI_ESP"
say "keys           : $KEYS"
say "mode           : $([ "$APPLY" -eq 1 ] && echo APPLY || echo DRY-RUN)"
say ""

sbctl status || true
say ""

# --- 1. sign the loader(s) ----------------------------------------------------
say "== signing the boot loader =="
shopt -s nullglob
loaders=("$EFI_ESP"/EFI/BOOT/BOOTX64.EFI "$EFI_ESP"/EFI/*/grubx64.efi "$EFI_ESP"/EFI/*/shimx64.efi)
found=0
for f in "${loaders[@]}"; do
    [ -f "$f" ] || continue
    found=1
    if sbverify --cert "$KEYS/db/db.pem" "$f" >/dev/null 2>&1; then
        say "  already signed with your db key: $f"
        continue
    fi
    run sbctl sign -s "$f"
done
[ "$found" -eq 1 ] || say "  no loader found under $EFI_ESP — check --efi-esp"

# --- 2. hash-enrol the two payload binaries -----------------------------------
enrol_hash() {
    local file="$1" label="$2" work
    work="$(mktemp -d)"
    local esl="$work/$label.esl" auth="$work/$label.auth"

    say ""
    say "== $label =="
    say "  file   : $file"
    say "  sha256 : $(sha256sum "$file" | cut -d' ' -f1)"
    say "  bytes  : $(stat -c %s "$file")"

    run hash-to-efi-sig-list "$file" "$esl"
    run sign-efi-sig-list -k "$KEYS/KEK/KEK.key" -c "$KEYS/KEK/KEK.pem" db "$esl" "$auth"

    if [ "$APPLY" -eq 1 ]; then
        # some kernels keep efivarfs attributes immutable
        chattr -i /sys/firmware/efi/efivars/db-* 2>/dev/null || true
        efi-updatevar -a -f "$auth" db
        chattr +i /sys/firmware/efi/efivars/db-* 2>/dev/null || true
        say "  appended to db"
    else
        say "  would append to db (append-only, PK untouched)"
    fi
    rm -rf "$work"
}

enrol_hash "$WRAPPER" AUTO
enrol_hash "$CHILD"   CHILD

# --- 3. report -----------------------------------------------------------------
say ""
say "== result =="
if [ "$APPLY" -eq 1 ]; then
    sbctl verify || true
    say ""
    say "db now holds (subjects only):"
    efi-readvar -v db 2>/dev/null | grep -iE 'subject|sha256' | head -40 || true
else
    say "dry run only — nothing was changed."
fi

cat <<'NEXT'

Next, in the firmware (ASUS TUF X570-Plus, BIOS 5021):
  Security -> Secure Boot -> Secure Boot Mode: Custom
  OS Type: Windows UEFI Mode        <- this is the state that ENFORCES Secure Boot
  Secure Boot: Enabled
  Save & Exit, then boot the GRUB entry "RTX 3090 internal unlock".

If it fails, read the wrapper's status output:
  EFI_SECURITY_VIOLATION at the child load -> the hash did not land in db
  EFI_CRC_ERROR                            -> the child file changed on disk
  firmware refuses before GRUB             -> GRUB is not signed / cert not in db

Way back out, safely, at any time:
  firmware -> Secure Boot: Disabled        (keys stay, nothing breaks)
  or -> Key Management -> Restore Factory Keys / Delete PK (then re-enrol)
The Windows volumes are not encrypted, so there is no BitLocker recovery to lose.
NEXT
