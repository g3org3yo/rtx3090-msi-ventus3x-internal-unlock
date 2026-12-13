#!/bin/sh
# Reorder the GRUB menu to: Windows unlocked, Windows stock, CachyOS unlocked,
# CachyOS, Advanced options, UEFI Firmware Settings, snapshots.
#
# Run INSIDE CachyOS (not from Windows, not through WinBtrfs):
#   sudo mount -L GPUUNLOCK /mnt/gpu
#   sudo sh /mnt/gpu/GRUB-REORDER/apply.sh
#
# Safe to read before running. Makes dated backups of every file it touches.
set -eu

SRC=${SRC:-/mnt/gpu/GRUB-REORDER}
STAMP=$(date +%Y%m%d-%H%M%S)

say() { printf '%s\n' "$*"; }

[ -f "$SRC/05_windows_entries" ] || { say "ERROR: $SRC/05_windows_entries not found. Mount the GPUUNLOCK volume first: sudo mount -L GPUUNLOCK /mnt/gpu"; exit 1; }
[ -f "$SRC/custom.cfg" ]         || { say "ERROR: $SRC/custom.cfg not found"; exit 1; }

say "== backups (stamp $STAMP) =="
cp -a /boot/grub/grub.cfg    "/boot/grub/grub.cfg.bak-$STAMP"
cp -a /boot/grub/custom.cfg  "/boot/grub/custom.cfg.bak-$STAMP" 2>/dev/null || say "  (no custom.cfg to back up)"
cp -a /etc/default/grub      "/etc/default/grub.bak-$STAMP"
say "  /boot/grub/grub.cfg.bak-$STAMP"
say "  /etc/default/grub.bak-$STAMP"

say "== install 05_windows_entries =="
install -m 0755 "$SRC/05_windows_entries" /etc/grub.d/05_windows_entries
say "  /etc/grub.d/05_windows_entries"

say "== neutralise custom.cfg (entries moved to 05) =="
install -m 0644 "$SRC/custom.cfg" /boot/grub/custom.cfg

say "== stop os-prober duplicating the Windows entry =="
if grep -q "^GRUB_DISABLE_OS_PROBER=" /etc/default/grub; then
	sed -i "s/^GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER='true'/" /etc/default/grub
else
	printf "%s\n" "GRUB_DISABLE_OS_PROBER='true'" >> /etc/default/grub
fi
grep '^GRUB_DISABLE_OS_PROBER' /etc/default/grub

say "== regenerate =="
grub-mkconfig -o /boot/grub/grub.cfg

say ""
say "== resulting order =="
grep -nE "^[[:space:]]*(menuentry|submenu) " /boot/grub/grub.cfg

say ""
say "Rollback:"
say "  sudo rm -f /etc/grub.d/05_windows_entries"
say "  sudo cp -a /boot/grub/custom.cfg.bak-$STAMP /boot/grub/custom.cfg"
say "  sudo cp -a /etc/default/grub.bak-$STAMP /etc/default/grub"
say "  sudo grub-mkconfig -o /boot/grub/grub.cfg"
