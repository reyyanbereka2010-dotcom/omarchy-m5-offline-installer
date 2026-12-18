#!/usr/bin/env bash
# Safely deletes the temporary OMARCHYOFF transfer partition created by
# make-transfer-partition.sh and expands macOS APFS (disk0s2) back to fill the freed space.
# Strictly guards against touching disk0s1/disk0s2 or any Apple APFS, EFI, or Linux partition.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Run this script in macOS Terminal." >&2
  exit 1
fi

VOL_LABEL="OMARCHYOFF"

TARGET_DEV=$(diskutil list -plist disk0 | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
matches = []
for disk in pl.get("AllDisksAndPartitions", []):
    for part in disk.get("Partitions", []):
        if part.get("VolumeName") == "OMARCHYOFF":
            matches.append(part.get("DeviceIdentifier", ""))
if not matches:
    sys.stderr.write("ERROR: No partition named OMARCHYOFF found on disk0.\n")
    sys.exit(1)
if len(matches) > 1:
    sys.stderr.write(f"ERROR: Multiple partitions named OMARCHYOFF found: {matches}. Aborting.\n")
    sys.exit(1)
print(matches[0])
')

if [[ "$TARGET_DEV" =~ ^disk0s[12]$ ]] || [[ ! "$TARGET_DEV" =~ ^disk0s[0-9]+$ ]]; then
  echo "ERROR: Refusing to touch partition $TARGET_DEV (safety guard)." >&2
  exit 1
fi

INFO_OUT=$(diskutil info -plist "$TARGET_DEV" | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
dev = pl.get("DeviceIdentifier", "")
vol = pl.get("VolumeName", "")
content = pl.get("Content", "")
fstype = pl.get("FilesystemType", "")
uuid = pl.get("DiskUUID", "")
size = int(pl.get("TotalSize") or pl.get("Size") or 0)
protected = {"Apple_APFS", "Apple_APFS_ISC", "Apple_APFS_Recovery", "EFI", "Linux Filesystem"}
if content in protected:
    sys.stderr.write(f"ERROR: Refusing protected partition {dev} (Content={content!r}).\n")
    sys.exit(1)
if vol != "OMARCHYOFF":
    sys.stderr.write(f"ERROR: {dev} VolumeName is {vol!r}, expected OMARCHYOFF.\n")
    sys.exit(1)
if size <= 0 or size > 10_000_000_000:
    sys.stderr.write(f"ERROR: {dev} size {size} bytes exceeds 10 GB safety limit.\n")
    sys.exit(1)
if content not in ("DOS_FAT_32", "Microsoft Basic Data") and fstype != "msdos":
    sys.stderr.write(f"ERROR: {dev} has unexpected type Content={content!r}, FilesystemType={fstype!r}.\n")
    sys.exit(1)
print(f"{dev}|{vol}|{uuid}|{size / 1e9:.2f} GB|{content or fstype}")
')

IFS='|' read -r DEV_NAME VOL_NAME DISK_UUID SIZE_HUMAN FS_HUMAN <<< "$INFO_OUT"

echo "=== Target temporary partition ==="
echo "  Device     : $DEV_NAME"
echo "  Volume     : $VOL_NAME"
echo "  DiskUUID   : $DISK_UUID"
echo "  Size       : $SIZE_HUMAN"
echo "  Filesystem : $FS_HUMAN"
echo ""

read -r -p "Delete $TARGET_DEV (OMARCHYOFF) and return its space to macOS? [y/N] " ans
if [[ ! "$ans" =~ ^[Yy]$ ]]; then
  echo "Cancelled. No changes made."
  exit 0
fi

echo ""
sudo -v
sudo diskutil unmount force "$TARGET_DEV" || true
sudo diskutil eraseVolume free none "$TARGET_DEV"
sudo diskutil apfs resizeContainer disk0s2 0

echo ""
echo "=== Disk layout AFTER cleanup ==="
diskutil list disk0
echo ""
echo "Cleanup complete: $TARGET_DEV was removed and macOS reclaimed the space."
