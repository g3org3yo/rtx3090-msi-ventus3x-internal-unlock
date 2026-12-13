GRUB menu reorder — ready to apply
==================================

WHY the menu was not in the wanted order
----------------------------------------
The two Windows entries lived in /boot/grub/custom.cfg, and GRUB sources that
file from /etc/grub.d/41_custom — a fixed slot that always comes AFTER
"UEFI Firmware Settings". Anything in custom.cfg is therefore pinned near the
bottom, no matter what else changes.

WHAT this package does
----------------------
1. Moves those two menuentries into /etc/grub.d/05_windows_entries (prefix 05
   runs right after 00_header, before every Linux entry). The bodies are moved
   byte for byte, not rewritten.
2. Empties custom.cfg so the entries are not emitted a second time at slot 41.
3. Sets GRUB_DISABLE_OS_PROBER='true' so 08_os-prober stops adding a third,
   duplicate "Windows Boot Manager" line.

RESULT — exactly the requested order
------------------------------------
  0  Windows 11 - RTX 3090 UNLOCKED
  1  Windows 11 - stock (no GPU unlock)
  2  CachyOS (RTX 3090 Unlocked)
  3  CachyOS Linux
  4  Advanced options for CachyOS Linux
  5  UEFI Firmware Settings
  6  CachyOS Linux snapshots

HOW to apply — from CachyOS, three commands
-------------------------------------------
  sudo mount -L GPUUNLOCK /mnt/gpu
  sudo sh /mnt/gpu/GRUB-REORDER/apply.sh
  sudo umount /mnt/gpu

The script backs up grub.cfg, custom.cfg and /etc/default/grub with a dated
stamp, then runs grub-mkconfig and prints the resulting order so you can see it
before rebooting.

NOTE — default selection
------------------------
GRUB_DEFAULT is 0 and the timeout is 5 s, so after this change an unattended
boot lands on the UNLOCKED Windows entry (today it lands on the stock Windows
Boot Manager). If you would rather keep stock as the default, add this line to
/etc/default/grub and re-run grub-mkconfig:

  GRUB_DEFAULT='win11-stock'

The display order does not change either way.

WHAT IS NOT TOUCHED
-------------------
* grubx64.efi / BOOTX64.EFI and every signed binary — no grub-install is run,
  so Secure Boot needs no re-signing and the db is not modified.
* grub-btrfs.cfg (rewritten by grub-btrfsd on every snapshot; the snapshots
  submenu already sits last, which is where you asked for it).
* The payload volume itself, H:\EFI\WindowsGPUUnlock\.

ROLLBACK
--------
  sudo rm -f /etc/grub.d/05_windows_entries
  sudo cp -a /boot/grub/custom.cfg.bak-<stamp> /boot/grub/custom.cfg
  sudo cp -a /etc/default/grub.bak-<stamp> /etc/default/grub
  sudo grub-mkconfig -o /boot/grub/grub.cfg

If the menu itself ever breaks, Windows is still reachable from the firmware
boot menu (F8) because the {bootmgr} NVRAM entry is independent of grub.cfg.

HOW to see the order yourself — from CachyOS
--------------------------------------------
  # every menuentry/submenu in the order GRUB will show them
  grep -nE "^[[:space:]]*(menuentry|submenu) " /boot/grub/grub.cfg

  # the file that was pinning the Windows entries at the bottom
  cat /boot/grub/custom.cfg

  # which generator scripts run, in order (their numeric prefix is the order)
  ls -1 /etc/grub.d/

  # re-read the same list after applying
  grep -nE "^[[:space:]]*(menuentry|submenu) " /boot/grub/grub.cfg
