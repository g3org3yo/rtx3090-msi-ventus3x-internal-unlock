#!/usr/bin/env bash
# Make the GPU-unlock payload trusted by YOUR OWN Secure Boot keys.
#
#   sudo ./tools/sb-enroll-payload.sh --dry-run                    # default, changes nothing
#   sudo ./tools/sb-enroll-payload.sh --apply                      # do it
#   sudo ./tools/sb-enroll-payload.sh --verify                     # only re-check db, change nothing
#
# READ THIS FIRST — enrolling does not make it boot.
# The child (UNLOCK-HEADLESS.EFI) reads the UEFI variable `SecureBoot` as its very
# first check and returns EFI_SECURITY_VIOLATION when it is 1:
#     CHECK stage=secure-boot status=0x800000000000001a
#     FINAL status=0x800000000000001a stage=secure-boot attempted=0
# With Secure Boot on the payload therefore refuses by design; trusting the chain
# only rules the firmware out as the suspect. Changing that needs the child patched
# and rebuilt (new child -> new GU_UNLOCK_SHA256 -> rebuilt wrapper).
#
# Trust rules (do not "improve" them without reading the source):
#   * GRUB / BOOTX64    -> signed with the db key (`sbctl sign -s`, survives updates)
#   * AUTO.EFI wrapper  -> signed with the db key, or its PE digest enrolled in db
#   * UNLOCK-HEADLESS.EFI (the child) -> PE digest enrolled in db, NEVER signed:
#     src/boot/handoff.c:209 compares its raw SHA-256 against GU_UNLOCK_SHA256 and
#     fails with EFI_CRC_ERROR if the bytes differ, so a signature breaks the contract.
#
# Which digest belongs in db: efitools' hash-to-efi-sig-list computes the PE/COFF
# Authenticode digest (sha256_get_pecoff_digest_mem), not the file's sha256sum — and
# that is what EDK2 compares for a PE image. Enrolling the raw sha256 never matches.
#
# Three things that bit us for real and are handled below:
#   1. efivarfs entries are immutable (chattr +i) and sometimes read-only, so
#      efi-updatevar fails with "Cannot write to db, wrong filesystem permissions".
#   2. efi-updatevar can fail silently, so the append is READ BACK from
#      /sys/firmware/efi/efivars and the script exits non-zero if it did not land.
#   3. on ASUS AMI 5021 the runtime write is refused even then ("Operation not
#      permitted"); BIOS -> Key Management -> DB Management -> Append is the way in.

set -uo pipefail

APPLY=0
VERIFY_ONLY=0
GPU_ESP="${GPU_ESP:-}"
EFI_ESP="${EFI_ESP:-/boot/efi}"
KEYS="${KEYS:-/var/lib/sbctl/keys}"

for arg in "$@"; do
    case "$arg" in
        --apply) APPLY=1 ;;
        --dry-run) APPLY=0 ;;
        --verify) VERIFY_ONLY=1; APPLY=0 ;;
        --gpu-esp=*) GPU_ESP="${arg#*=}" ;;
        --efi-esp=*) EFI_ESP="${arg#*=}" ;;
        --keys=*) KEYS="${arg#*=}" ;;
        -h|--help) sed -n '3,37p' "$0"; exit 0 ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

say() { printf '%s\n' "$*"; }
run() {
    if [ "$APPLY" -eq 1 ]; then say "+ $*"; "$@"; else say "  would run: $*"; fi
}

[ "$(id -u)" -eq 0 ] || { echo "run me with sudo" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1  (install: pacman -S $2)" >&2; exit 1; }; }
need sbctl "sbctl"
need sbsign "sbsigntools"
need sbverify "sbsigntools"
need hash-to-efi-sig-list "efitools"
need od "coreutils"

db_var() { ls /sys/firmware/efi/efivars/db-????-* 2>/dev/null | grep -v -e dbx -e dbDefault | head -1; }

# The digest efitools enrols, and the only value the firmware will ever match.
pe_digest() {             # $1 = file
    local d out
    d="$(mktemp -d)" || return 1
    out="$(hash-to-efi-sig-list "$1" "$d/x.esl" 2>/dev/null)" || { rm -rf "$d"; return 1; }
    rm -rf "$d"
    printf '%s\n' "$out" | sed -n 's/^HASH IS //p' | head -n1 | tr 'A-F' 'a-f'
}

verify_hash() {           # $1 = lower-case hex PE digest
    local hex="$1" f
    f="$(db_var)"
    [ -n "$f" ] || { say "  cannot read the db variable at all"; return 1; }
    if od -An -tx1 -v "$f" | tr -d ' \n' | grep -qi "$hex"; then
        say "  VERIFIED: PE digest $hex is in db"
        return 0
    fi
    say "  NOT IN db: PE digest $hex"
    return 1
}

# --- locate the payload volume ------------------------------------------------
if [ -z "$GPU_ESP" ]; then
    GPU_ESP="$(findmnt -n -o TARGET -L GPUUNLOCK 2>/dev/null || true)"
fi
if [ -z "$GPU_ESP" ]; then
    for d in /mnt/gpu /run/media/*/GPUUNLOCK; do [ -d "$d/EFI" ] && GPU_ESP="$d" && break; done
fi

WRAPPER="${GPU_ESP:+$GPU_ESP/EFI/WindowsGPUUnlock/AUTO.EFI}"
CHILD="${GPU_ESP:+$GPU_ESP/EFI/WindowsGPUUnlock/UNLOCK-HEADLESS.EFI}"

say "payload volume : ${GPU_ESP:-<not found>}"
say "GRUB ESP       : $EFI_ESP"
say "keys           : $KEYS"
say "mode           : $([ "$APPLY" -eq 1 ] && echo APPLY || { [ "$VERIFY_ONLY" -eq 1 ] && echo VERIFY || echo DRY-RUN; })"
say ""
sbctl status || true
say ""
say "reminder: the child refuses to run while Secure Boot is on"
say "          (stage=secure-boot, EFI_SECURITY_VIOLATION, attempted=0)."
say "          Enrolling its digest makes the chain trusted, not the payload willing."
say ""

# --- 0. verify-only -----------------------------------------------------------
if [ "$VERIFY_ONLY" -eq 1 ]; then
    [ -n "$GPU_ESP" ] && [ -f "$CHILD" ] || { echo "pass --gpu-esp=/mnt/gpu to check the hash" >&2; exit 1; }
    hex="$(pe_digest "$CHILD")" || { echo "hash-to-efi-sig-list failed" >&2; exit 1; }
    say "child PE digest  = $hex   (this is what db must contain)"
    say "child raw sha256 = $(sha256sum "$CHILD" | cut -d' ' -f1)   (the GU_UNLOCK_SHA256 pin)"
    verify_hash "$hex" || exit 1
    sbctl verify || true
    exit 0
fi

[ -n "$GPU_ESP" ] || { echo "no volume labelled GPUUNLOCK mounted; pass --gpu-esp=/run/media/..." >&2; exit 1; }
[ -f "$WRAPPER" ] || { echo "not found: $WRAPPER" >&2; exit 1; }
[ -f "$CHILD" ]   || { echo "not found: $CHILD" >&2; exit 1; }

# --- 1. sign the loader(s) ----------------------------------------------------
say "== boot loader =="
shopt -s nullglob
for f in "$EFI_ESP"/EFI/BOOT/BOOTX64.EFI "$EFI_ESP"/EFI/*/grubx64.efi "$EFI_ESP"/EFI/*/shimx64.efi; do
    [ -f "$f" ] || continue
    if sbverify --cert "$KEYS/db/db.pem" "$f" >/dev/null 2>&1; then
        say "  already signed with your db key: $f"
    else
        run sbctl sign -s "$f"
    fi
done

# --- 2. wrapper: signature is enough, hash only if unsigned -------------------
say ""
say "== AUTO.EFI (wrapper) =="
say "  file   : $WRAPPER"
say "  bytes  : $(stat -c %s "$WRAPPER")"
say "  sha256 : $(sha256sum "$WRAPPER" | cut -d' ' -f1)"
if sbverify --cert "$KEYS/db/db.pem" "$WRAPPER" >/dev/null 2>&1; then
    say "  already signed with your db key -> no db entry needed"
    WRAPPER_NEEDS_HASH=0
else
    say "  unsigned -> will enrol its PE digest in db"
    WRAPPER_NEEDS_HASH=1
fi

# --- 3. child: hash only ------------------------------------------------------
say ""
say "== UNLOCK-HEADLESS.EFI (child) =="
say "  file   : $CHILD"
say "  bytes  : $(stat -c %s "$CHILD")"
say "  sha256 : $(sha256sum "$CHILD" | cut -d' ' -f1)   (pinned in handoff.c as GU_UNLOCK_SHA256)"
say "  digest : $(pe_digest "$CHILD")   <- this is what db must contain"

# --- 4. make efivarfs writable ------------------------------------------------
if [ "$APPLY" -eq 1 ]; then
    say ""
    say "== writable efivarfs =="
    if findmnt -no OPTIONS /sys/firmware/efi/efivars | grep -q '\bro\b'; then
        say "  remounting /sys/firmware/efi/efivars rw"
        mount -o remount,rw /sys/firmware/efi/efivars || say "  remount failed (continuing)"
    else
        say "  already mounted rw"
    fi
    say "  clearing the immutable attribute (systemd sets it by design)"
    chattr -i /sys/firmware/efi/efivars/db-????-* 2>/dev/null || say "  chattr -i: nothing to do"
fi

# --- 5. enrol + read back -----------------------------------------------------
enrol_hash() {            # $1 file, $2 label
    local file="$1" label="$2" work esl auth hex
    work="$(mktemp -d)"
    esl="$work/$label.esl"; auth="$work/$label.auth"
    hex="$(pe_digest "$file")"
    [ -n "$hex" ] || { say "  cannot compute the PE digest of $file"; rm -rf "$work"; return 1; }

    say ""
    say "== enrolling $label =="
    run hash-to-efi-sig-list "$file" "$esl" || { say "  hash-to-efi-sig-list failed"; rm -rf "$work"; return 1; }
    run sign-efi-sig-list -k "$KEYS/KEK/KEK.key" -c "$KEYS/KEK/KEK.pem" db "$esl" "$auth" \
        || { say "  sign-efi-sig-list failed"; rm -rf "$work"; return 1; }

    if [ "$APPLY" -eq 1 ]; then
        if ! efi-updatevar -a -f "$auth" db; then
            say "  efi-updatevar FAILED - db unchanged."
            say "  this firmware refuses runtime db writes; append the signed file instead:"
            say "  BIOS -> Key Management -> DB Management -> Append -> $label.auth"
            cp -f "$auth" "$GPU_ESP/$label.auth" 2>/dev/null && say "  saved it as $GPU_ESP/$label.auth"
            rm -rf "$work"; return 1
        fi
        sleep 1
        verify_hash "$hex" || { rm -rf "$work"; return 1; }
    else
        say "  would append to db, then read it back to prove it landed"
    fi
    rm -rf "$work"
}

rc=0
[ "$WRAPPER_NEEDS_HASH" -eq 1 ] && { enrol_hash "$WRAPPER" AUTO || rc=1; } \
    || say ""
enrol_hash "$CHILD" CHILD || rc=1

# --- 6. restore the immutable attribute ---------------------------------------
if [ "$APPLY" -eq 1 ]; then
    chattr +i /sys/firmware/efi/efivars/db-????-* 2>/dev/null || true
fi

# --- 7. report ----------------------------------------------------------------
say ""
say "== result =="
if [ "$APPLY" -eq 1 ]; then
    say "db size now: $(stat -c %s "$(db_var)" 2>/dev/null || echo '?') bytes"
    sbctl verify || true
    [ "$rc" -eq 0 ] && say "OK — everything the boot chain needs is now trusted." \
                    || say "INCOMPLETE — see the NOT IN db lines above."
else
    say "dry run only — nothing was changed."
fi

cat <<'NEXT'

Firmware, ASUS TUF X570-Plus BIOS 5021:
  Security -> Secure Boot -> Secure Boot Mode: Custom
  OS Type: Windows UEFI Mode        <- this is the enforcing state
  Secure Boot: Enabled

What the entry does with Secure Boot on, whatever is enrolled:
  FINAL status=0x800000000000001a stage=secure-boot attempted=0
  the child reads the `SecureBoot` variable and refuses before touching the GPU.

Other signatures, for completeness:
  EFI_CRC_ERROR        -> the child file changed on disk (GU_UNLOCK_SHA256 pin)
  refused before GRUB  -> GRUB not signed / its cert not in db

Way out at any time: Secure Boot: Disabled (keys stay), or
Key Management -> Restore Factory Keys / Delete PK.
NEXT

exit "$rc"
