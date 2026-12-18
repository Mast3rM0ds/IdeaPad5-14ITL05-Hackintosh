#!/usr/bin/env bash
# Copies the OpenCore EFI built by 1401-linux.sh onto this PC's own EFI system partition (the one Fedora already uses),
# so macOS boots without the USB stick, and adds an "OpenCore" entry to the firmware's boot menu.
#
#   sudo ./install-efi.sh                      copy work/efi/EFI/OC to the ESP and add the boot entry
#   options: --src DIR     the built EFI folder (default: work/efi/EFI, or the stick's EFI if you mount it and pass it)
#            --esp X       the ESP: a mount point or a partition (/dev/nvme0n1p1); default: what Fedora mounts at /boot/efi
#            --no-entry    do not touch the firmware boot menu (copy only)
#            --dry-run     show what would happen, change nothing
#
# Only EFI/OC is written. EFI/BOOT, EFI/fedora and everything else on the ESP are never touched, so Fedora keeps booting.
# OpenCore's own picker then lists Fedora next to macOS (Misc > Security > ScanPolicy 0 in the 1401 config).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/work/efi/EFI"; ESP=""; ENTRY=1; DRY=0; MOUNTED_BY_US=""
die() { echo "STOP $*" >&2; exit 1; }
run() { if [ "$DRY" = 1 ]; then echo "DRY  $*"; else "$@"; fi; }

while [ $# -gt 0 ]; do
  case "$1" in
    --src) SRC="$2"; shift 2;;
    --esp) ESP="$2"; shift 2;;
    --no-entry) ENTRY=0; shift;;
    --dry-run) DRY=1; shift;;
    *) sed -n '2,13p' "$0"; exit 1;;
  esac
done
[ "$(id -u)" = 0 ] || die "run it with sudo"
[ -f "$SRC/OC/OpenCore.efi" ] && [ -f "$SRC/OC/config.plist" ] || die "$SRC has no OC/OpenCore.efi and OC/config.plist: run './1401-linux.sh build' first, or pass --src"

cleanup() { [ -n "$MOUNTED_BY_US" ] && umount "$MOUNTED_BY_US" 2>/dev/null && rmdir "$MOUNTED_BY_US" 2>/dev/null || true; }
trap cleanup EXIT

# ---- find the ESP ----
if [ -z "$ESP" ]; then
  for m in /boot/efi /efi; do
    if mountpoint -q "$m" 2>/dev/null && [ "$(findmnt -no FSTYPE "$m")" = vfat ]; then ESP="$m"; break; fi
  done
fi
if [ -z "$ESP" ]; then
  mapfile -t cand < <(lsblk -rno PATH,PARTTYPE | awk 'tolower($2)=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1}')
  [ ${#cand[@]} -eq 1 ] || die "found ${#cand[@]} EFI partitions (${cand[*]:-none}); say which with --esp /dev/nvme0n1p1"
  ESP="${cand[0]}"
fi
if [ -b "$ESP" ]; then
  DEV="$ESP"
  ESP="$(findmnt -no TARGET "$DEV" | head -1 || true)"
  if [ -z "$ESP" ]; then
    ESP="$(mktemp -d /tmp/esp.XXXXXX)"; run mount -t vfat "$DEV" "$ESP"; MOUNTED_BY_US="$ESP"
  fi
else
  [ -d "$ESP" ] || die "$ESP is not a folder or a partition"
  DEV="$(findmnt -no SOURCE "$ESP" 2>/dev/null || true)"
fi
echo "EFI partition: ${DEV:-?} mounted at $ESP"
if [ -n "${DEV:-}" ]; then
  case "$(lsblk -no TRAN "/dev/$(lsblk -no PKNAME "$DEV" 2>/dev/null | head -1)" 2>/dev/null | head -1)" in
    usb) die "$DEV is on a USB disk, not on your internal drive. Pass the NVMe's EFI partition with --esp";;
  esac
fi
[ "$DRY" = 1 ] || [ -d "$ESP/EFI" ] || die "$ESP has no EFI folder: is it really the EFI system partition?"

# ---- space ----
need=$(du -sk "$SRC/OC" | cut -f1); have=$(df -Pk "$ESP" | awk 'NR==2{print $4}')
echo "OpenCore needs $((need / 1024)) MiB, the partition has $((have / 1024)) MiB free"
[ "$have" -gt $((need + 20480)) ] || die "not enough free space on the EFI partition (needs $((need / 1024)) MiB + 20 MiB spare). Remove old kernels' boot files in $ESP/EFI or use a smaller build"

# ---- copy: EFI/OC only; the old copy is kept next to it ----
STAMP="$(date +%Y%m%d-%H%M%S)"
if [ -d "$ESP/EFI/OC" ]; then
  echo "an OpenCore folder is already there: kept as EFI/OC.old-$STAMP"
  run mv "$ESP/EFI/OC" "$ESP/EFI/OC.old-$STAMP"
  ls -d "$ESP"/EFI/OC.old-* 2>/dev/null | head -n -2 | while read -r o; do run rm -rf "$o"; done   # keep the last two
fi
run mkdir -p "$ESP/EFI"
run cp -r "$SRC/OC" "$ESP/EFI/OC"
run sync
if [ "$DRY" = 0 ]; then
  diff -r "$SRC/OC" "$ESP/EFI/OC" >/dev/null || die "the copy on the EFI partition differs from the build. The old folder is EFI/OC.old-$STAMP"
  echo "OK EFI/OC copied and checked"
fi

# ---- firmware boot entry ----
if [ "$ENTRY" = 1 ]; then
  command -v efibootmgr >/dev/null || die "efibootmgr is missing (sudo dnf install efibootmgr). The files are copied; add the entry later or boot it from the firmware's own boot menu (F11)"
  [ -d /sys/firmware/efi ] || die "this Linux was not booted in UEFI mode, so the boot menu can't be edited"
  [ -n "${DEV:-}" ] || die "no partition for $ESP, so no boot entry made (use --esp /dev/nvme0n1p1)"
  DISK="/dev/$(lsblk -no PKNAME "$DEV" | head -1)"; PART="$(cat "/sys/class/block/$(basename "$DEV")/partition")"
  echo "boot order before: $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')"
  for old in $(efibootmgr | awk '/^Boot[0-9A-Fa-f]{4}\*? OpenCore([ \t]|$)/{sub(/^Boot/,"");sub(/\*.*/,"");print}'); do run efibootmgr -q -B -b "$old"; done
  run efibootmgr -q -c -d "$DISK" -p "$PART" -L OpenCore -l '\EFI\OC\OpenCore.efi'
  if [ "$DRY" = 0 ]; then
    new=$(efibootmgr | awk '/^Boot[0-9A-Fa-f]{4}\*? OpenCore([ \t]|$)/{sub(/^Boot/,"");sub(/\*.*/,"");print; exit}')
    echo "OK boot entry Boot$new \"OpenCore\" is now first. Undo with: sudo efibootmgr -B -b $new"
    echo "boot order now:    $(efibootmgr | awk -F': ' '/^BootOrder/{print $2}')"
  fi
fi
echo "Done. Fedora's files were not changed. Keep the stick until macOS boots from the drive on its own."
