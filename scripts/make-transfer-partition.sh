#!/usr/bin/env bash
# Creates (or reuses) a temporary ~6.6 GB FAT32 (MS-DOS) transfer partition labeled
# OMARCHYOFF by shrinking macOS APFS (disk0s2), packs Omarchy-Offline-Full into a single
# uncompressed pax .tar (preserving ':' filenames and permissions), writes a SHA-256
# checksum + Linux runners (/Volumes/OMARCHYOFF/{run.sh,finish.sh}), and leaves EFI and
# Linux partitions untouched.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Run this script in macOS Terminal." >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

if [[ -n "${BUNDLE_DIR:-}" ]]; then
  SRC_DIR="$BUNDLE_DIR"
elif [[ -d "$REPO_ROOT/Omarchy-Offline-Full" ]]; then
  SRC_DIR="$REPO_ROOT/Omarchy-Offline-Full"
else
  SRC_DIR="$HOME/Downloads/Omarchy-Offline-Full"
fi

SRC_DIR="${SRC_DIR%/}"
SRC_PARENT="$(dirname -- "$SRC_DIR")"
SRC_BASE="$(basename -- "$SRC_DIR")"
VOL_LABEL="OMARCHYOFF"
VOL_PATH="/Volumes/$VOL_LABEL"

INSTALL_SCRIPT=""
if [[ -f "$SCRIPT_DIR/install-offline.sh" ]]; then
  INSTALL_SCRIPT="$SCRIPT_DIR/install-offline.sh"
elif [[ -f "$SRC_DIR/install-offline.sh" ]]; then
  INSTALL_SCRIPT="$SRC_DIR/install-offline.sh"
fi

if [[ ! -d "$SRC_DIR" ]] || [[ ! -d "$SRC_DIR/pkgs" ]] || [[ -z "$INSTALL_SCRIPT" ]]; then
  echo "ERROR: Missing complete offline bundle at $SRC_DIR (or install-offline.sh)." >&2
  exit 1
fi

SRC_PKGS=$(find "$SRC_DIR/pkgs" -maxdepth 1 -type f \( -name '*.pkg.tar.xz' -o -name '*.pkg.tar.zst' \) | wc -l | tr -d ' ')
if [[ -z "$SRC_PKGS" ]] || (( 10#$SRC_PKGS < 1 )); then
  echo "ERROR: No .pkg.tar.xz/.zst packages found in $SRC_DIR/pkgs" >&2
  exit 1
fi
echo "Source bundle verified: $SRC_DIR ($SRC_PKGS packages)"
echo "Installer script      : $INSTALL_SCRIPT"

echo ""
echo "Enter your Mac login password if asked — needed once to create the temporary ~6.6 GB"
echo "OMARCHYOFF transfer partition without touching your EFI or Linux partitions."
sudo -v

echo ""
echo "=== Disk layout BEFORE ==="
diskutil list disk0

EXISTING_DEV=$(diskutil list -plist disk0 | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
for disk in pl.get("AllDisksAndPartitions", []):
    for part in disk.get("Partitions", []):
        if part.get("VolumeName") == "OMARCHYOFF":
            print(part.get("DeviceIdentifier", ""))
            sys.exit(0)
')

if [[ -n "$EXISTING_DEV" ]]; then
  if [[ "$EXISTING_DEV" =~ ^disk0s[12]$ ]] || [[ ! "$EXISTING_DEV" =~ ^disk0s[0-9]+$ ]]; then
    echo "ERROR: Unexpected protected partition $EXISTING_DEV has label $VOL_LABEL. Aborting." >&2
    exit 1
  fi
  diskutil info -plist "$EXISTING_DEV" | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
dev = pl.get("DeviceIdentifier", "")
vol = pl.get("VolumeName", "")
content = pl.get("Content", "")
fstype = pl.get("FilesystemType", "")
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
'
  echo ""
  echo "Found existing transfer partition $EXISTING_DEV ($VOL_LABEL); reusing it without resizing."
  MOUNT_PT=$(diskutil info -plist "$EXISTING_DEV" | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
print(pl.get("MountPoint", ""))
')
  if [[ -z "$MOUNT_PT" ]]; then
    sudo diskutil mount "$EXISTING_DEV"
  fi
else
  APFS_CONTENT=$(diskutil info -plist disk0s2 | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
print(pl.get("Content", ""))
')
  if [[ "$APFS_CONTENT" != "Apple_APFS" ]]; then
    echo "ERROR: Expected disk0s2 to be Apple_APFS (got: ${APFS_CONTENT:-unknown}). Aborting." >&2
    exit 1
  fi

  NEW_GB=$(diskutil apfs resizeContainer disk0s2 limits -plist | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
current = int(pl["CurrentSize"])
min_pref = int(pl["MinimumSizePreferred"])
target_bytes = current - 6_442_450_944  # shrink by 6 GiB
new_gb = target_bytes // 1_000_000_000
headroom = (new_gb * 1_000_000_000) - min_pref
alloc = current - (new_gb * 1_000_000_000)
if headroom < 20_000_000_000:
    sys.stderr.write(f"ERROR: Insufficient APFS headroom ({headroom / 1e9:.2f} GB < 20 GB minimum).\n")
    sys.exit(1)
if alloc < 5_000_000_000:
    sys.stderr.write(f"ERROR: Computed partition size too small ({alloc / 1e9:.2f} GB < 5 GB).\n")
    sys.exit(1)
print(new_gb)
')

  echo ""
  echo "Shrinking disk0s2 to ${NEW_GB}g and creating MS-DOS (FAT32) partition $VOL_LABEL..."
  sudo diskutil apfs resizeContainer disk0s2 "${NEW_GB}g" MS-DOS "$VOL_LABEL" 0

  for _ in {1..10}; do
    [[ -d "$VOL_PATH" ]] && break
    sleep 1
  done

  if [[ ! -d "$VOL_PATH" ]]; then
    NEW_DEV=$(diskutil list -plist disk0 | python3 -c '
import plistlib, sys
pl = plistlib.loads(sys.stdin.buffer.read())
for disk in pl.get("AllDisksAndPartitions", []):
    for part in disk.get("Partitions", []):
        if part.get("VolumeName") == "OMARCHYOFF":
            print(part.get("DeviceIdentifier", ""))
            sys.exit(0)
')
    if [[ -n "$NEW_DEV" ]]; then
      sudo diskutil mount "$NEW_DEV"
    fi
  fi
fi

if [[ ! -d "$VOL_PATH" ]]; then
  echo "ERROR: $VOL_PATH did not mount." >&2
  exit 1
fi

MOUNT_CHECK=$(df "$VOL_PATH" | awk 'NR==2 {print $NF}')
if [[ "$MOUNT_CHECK" != "$VOL_PATH" ]]; then
  echo "ERROR: $VOL_PATH is not a separate mountpoint (got $MOUNT_CHECK)." >&2
  exit 1
fi

touch "$VOL_PATH/.metadata_never_index" 2>/dev/null || true
rm -f "$VOL_PATH/omarchy-offline.tar" "$VOL_PATH/omarchy-offline.tar.sha256" "$VOL_PATH/run.sh" "$VOL_PATH/finish.sh" "$VOL_PATH/install-offline.sh"

AVAIL_MB=$(df -m "$VOL_PATH" | awk 'NR==2 {print $4}')
if [[ -z "$AVAIL_MB" ]] || (( 10#$AVAIL_MB < 3500 )); then
  echo "ERROR: Need at least 3500 MB free on $VOL_PATH (found ${AVAIL_MB:-0} MB)." >&2
  exit 1
fi
echo "Mounted $VOL_PATH with ${AVAIL_MB} MB available."

echo ""
echo "Packing $SRC_DIR into $VOL_PATH/omarchy-offline.tar (preserving ':' filenames)..."
if [[ "$SRC_BASE" == "Omarchy-Offline-Full" ]]; then
  COPYFILE_DISABLE=1 tar --format pax --no-xattrs --no-mac-metadata \
    -cf "$VOL_PATH/omarchy-offline.tar" \
    -C "$SRC_PARENT" "$SRC_BASE"
else
  COPYFILE_DISABLE=1 tar --format pax --no-xattrs --no-mac-metadata \
    -s "|^${SRC_BASE}|Omarchy-Offline-Full|" \
    -cf "$VOL_PATH/omarchy-offline.tar" \
    -C "$SRC_PARENT" "$SRC_BASE"
fi

TAR_BYTES=$(stat -f%z "$VOL_PATH/omarchy-offline.tar")
if (( TAR_BYTES <= 1000000000 || TAR_BYTES >= 4294967295 )); then
  echo "ERROR: Archive size $TAR_BYTES bytes is out of expected FAT32 range (1 GB .. 4 GiB)." >&2
  exit 1
fi

TAR_LIST=$(tar -tf "$VOL_PATH/omarchy-offline.tar")
TAR_PKGS=$(printf '%s\n' "$TAR_LIST" | grep -Ec '^Omarchy-Offline-Full/pkgs/.*\.pkg\.tar\.(xz|zst)$' || true)
TAR_COLONS=$(printf '%s\n' "$TAR_LIST" | grep -c ':' || true)

if [[ "$TAR_PKGS" -ne "$SRC_PKGS" ]]; then
  echo "ERROR: Package count mismatch in tar ($TAR_PKGS vs source $SRC_PKGS)." >&2
  exit 1
fi
if (( 10#$TAR_COLONS < 1 )); then
  echo "ERROR: Expected ':' filenames inside tar archive were not found." >&2
  exit 1
fi

echo "Verified tar archive: $TAR_BYTES bytes, $TAR_PKGS/$SRC_PKGS packages, $TAR_COLONS ':' paths intact."

echo "Computing SHA-256 checksum..."
(cd "$VOL_PATH" && shasum -a 256 omarchy-offline.tar > omarchy-offline.tar.sha256)

cp -f "$INSTALL_SCRIPT" "$VOL_PATH/install-offline.sh"

cat > "$VOL_PATH/run.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]] || [[ "$(uname -m)" != "aarch64" ]]; then
  echo "ERROR: Run this script inside Aurora Arch Linux ARM (aarch64)." >&2
  exit 1
fi

SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
RUN_TS="$(date +%Y%m%d-%H%M%S)"

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  echo "ERROR: Run this WITHOUT sudo: bash $SRC_DIR/run.sh (it will ask for your password once)." >&2
  exit 1
fi

echo "==> Enter your Linux password once (kept active during the offline install)..."
sudo -v
(while true; do sleep 45; sudo -n true 2>/dev/null || exit; done) &
SUDO_KEEPALIVE_PID=$!
INSTALL_STARTED=0
cleanup() {
  if [[ "$INSTALL_STARTED" -eq 1 && -f "$HOME/omarchy-offline-upgrade.log" ]]; then
    sleep 0.2
    local saved_ts=0
    local saved_last=0
    if sudo cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/install-${RUN_TS}.log" 2>/dev/null || \
       cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/install-${RUN_TS}.log" 2>/dev/null; then
      saved_ts=1
    fi
    if sudo cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/last-install.log" 2>/dev/null || \
       cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/last-install.log" 2>/dev/null; then
      saved_last=1
    fi
    if [[ "$saved_ts" -eq 1 || "$saved_last" -eq 1 ]]; then
      sync || true
      echo "==> Saved installer log to $SRC_DIR/install-${RUN_TS}.log (and last-install.log)"
    fi
  fi
  kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup EXIT

FREE_GB=$(df -BG --output=avail /var/tmp | tail -n1 | tr -dc '0-9')
if [[ -z "$FREE_GB" ]] || (( 10#$FREE_GB < 13 )); then
  echo "ERROR: Need at least 13 GiB free on /var/tmp (found ${FREE_GB:-0} GiB)." >&2
  exit 1
fi

echo "==> Verifying offline archive integrity (sha256sum)..."
(cd "$SRC_DIR" && sha256sum -c omarchy-offline.tar.sha256)

echo "==> Extracting Omarchy-Offline-Full to /var/tmp/omarchy-offline..."
sudo rm -rf /var/tmp/omarchy-offline
sudo mkdir -p /var/tmp/omarchy-offline
sudo tar --warning=no-unknown-keyword -xf "$SRC_DIR/omarchy-offline.tar" -C /var/tmp/omarchy-offline
if [[ -f "$SRC_DIR/install-offline.sh" ]]; then
  echo "==> Applying updated install-offline.sh from $SRC_DIR..."
  sudo cp -f "$SRC_DIR/install-offline.sh" /var/tmp/omarchy-offline/Omarchy-Offline-Full/install-offline.sh
fi
sudo chown -R "$USER:$USER" /var/tmp/omarchy-offline
sudo chmod -R a+rX /var/tmp/omarchy-offline

if [[ -z "${OMARCHY_WIFI_MAC:-}" && -r "$SRC_DIR/wifi-mac.txt" ]]; then
  OMARCHY_WIFI_MAC="$(tr -d '[:space:]' < "$SRC_DIR/wifi-mac.txt" 2>/dev/null || true)"
  export OMARCHY_WIFI_MAC
fi
if [[ -z "${OMARCHY_WIFI_MAC_HW:-}" && -r "$SRC_DIR/wifi-mac-hw.txt" ]]; then
  OMARCHY_WIFI_MAC_HW="$(tr -d '[:space:]' < "$SRC_DIR/wifi-mac-hw.txt" 2>/dev/null || true)"
  export OMARCHY_WIFI_MAC_HW
fi

echo "==> Running offline Omarchy 4.6.1 installer..."
if [[ -s "$HOME/omarchy-offline-upgrade.log" ]]; then
  cp -f "$HOME/omarchy-offline-upgrade.log" "$HOME/omarchy-offline-upgrade.prev-${RUN_TS}.log" 2>/dev/null || true
fi
INSTALL_STARTED=1
RC=0
bash /var/tmp/omarchy-offline/Omarchy-Offline-Full/install-offline.sh || RC=$?

if [[ "$RC" -eq 0 ]]; then
  sudo rm -rf /var/tmp/omarchy-offline
  echo "Done! Now run: sudo reboot"
else
  echo "ERROR: install-offline.sh failed (exit $RC). Leaving /var/tmp/omarchy-offline for debugging." >&2
  exit "$RC"
fi
EOF

cat > "$VOL_PATH/finish.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]] || [[ "$(uname -m)" != "aarch64" ]]; then
  echo "ERROR: Run this script inside Aurora Arch Linux ARM (aarch64)." >&2
  exit 1
fi

SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
RUN_TS="$(date +%Y%m%d-%H%M%S)"

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  echo "ERROR: Run WITHOUT sudo: bash $SRC_DIR/finish.sh" >&2
  exit 1
fi

if [[ ! -f "$SRC_DIR/install-offline.sh" ]]; then
  echo "ERROR: Missing $SRC_DIR/install-offline.sh" >&2
  exit 1
fi

if [[ -z "${OMARCHY_WIFI_MAC:-}" && -r "$SRC_DIR/wifi-mac.txt" ]]; then
  OMARCHY_WIFI_MAC="$(tr -d '[:space:]' < "$SRC_DIR/wifi-mac.txt" 2>/dev/null || true)"
  export OMARCHY_WIFI_MAC
fi
if [[ -z "${OMARCHY_WIFI_MAC_HW:-}" && -r "$SRC_DIR/wifi-mac-hw.txt" ]]; then
  OMARCHY_WIFI_MAC_HW="$(tr -d '[:space:]' < "$SRC_DIR/wifi-mac-hw.txt" 2>/dev/null || true)"
  export OMARCHY_WIFI_MAC_HW
fi

echo "==> Enter your Linux password once (kept active while finishing setup)..."
sudo -v
(while true; do sleep 45; sudo -n true 2>/dev/null || exit; done) &
SUDO_KEEPALIVE_PID=$!
INSTALL_STARTED=0
cleanup() {
  if [[ "$INSTALL_STARTED" -eq 1 && -f "$HOME/omarchy-offline-upgrade.log" ]]; then
    sleep 0.2
    local saved_ts=0
    local saved_last=0
    if sudo cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/finish-${RUN_TS}.log" 2>/dev/null || \
       cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/finish-${RUN_TS}.log" 2>/dev/null; then
      saved_ts=1
    fi
    if sudo cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/last-install.log" 2>/dev/null || \
       cp -f "$HOME/omarchy-offline-upgrade.log" "$SRC_DIR/last-install.log" 2>/dev/null; then
      saved_last=1
    fi
    if [[ "$saved_ts" -eq 1 || "$saved_last" -eq 1 ]]; then
      sync || true
      echo "==> Saved finish log to $SRC_DIR/finish-${RUN_TS}.log (and last-install.log)"
    fi
  fi
  kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup EXIT

if [[ -s "$HOME/omarchy-offline-upgrade.log" ]]; then
  cp -f "$HOME/omarchy-offline-upgrade.log" "$HOME/omarchy-offline-upgrade.prev-${RUN_TS}.log" 2>/dev/null || true
fi

echo "==> Finishing Omarchy 4.6.1 setup (skipping already-installed packages)..."
INSTALL_STARTED=1
RC=0
OMARCHY_SKIP_PACKAGES=1 bash "$SRC_DIR/install-offline.sh" || RC=$?

if [[ "$RC" -eq 0 ]]; then
  sudo rm -rf /var/tmp/omarchy-offline /tmp/omarchy-offline-repo 2>/dev/null || true
  echo "Done! All set — now run: sudo reboot"
else
  echo "ERROR: install-offline.sh failed (exit $RC). Leaving /var/tmp/omarchy-offline and /tmp/omarchy-offline-repo for debugging." >&2
  exit "$RC"
fi
EOF
chmod +x "$VOL_PATH/install-offline.sh" "$VOL_PATH/run.sh" "$VOL_PATH/finish.sh" 2>/dev/null || true

sync

echo ""
echo "=== Disk layout AFTER ==="
diskutil list disk0

echo ""
echo "=================================================================="
echo " TRANSFER PARTITION READY: $VOL_PATH"
echo "=================================================================="
echo "Next steps:"
echo "  1. Reboot/switch into Linux and run:"
echo "       sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/run.sh"
echo "     (Or if only finishing [6/9]-[9/9] after packages are already installed:)"
echo "       sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/finish.sh"
echo "       sudo reboot"
echo ""
echo "  2. Later, back in macOS, remove the temporary partition and reclaim space:"
echo "       bash ./scripts/remove-transfer-partition.sh"
echo "=================================================================="
