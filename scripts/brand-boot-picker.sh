#!/usr/bin/env bash
# Renames the unsealed Aurora Alarm / Omarchy APFS System stub volume (inside a <= 10 GB container)
# to "Omarchy" and replaces its .VolumeIcon.icns.
# Auto-detects the single matching stub volume, or accepts --uuid <UUID>.
# If --icon is not supplied, downloads the official Omarchy icon.png and builds a temporary .icns.
# Pass --revert to restore "Aurora Alarm" and $HOME/Downloads/aurora-original-VolumeIcon.icns.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Run this script in macOS Terminal." >&2
  exit 1
fi

DEFAULT_ICON_URL="https://raw.githubusercontent.com/omacom/omarchy/quattro/icon.png"
ICON_BAK="$HOME/Downloads/aurora-original-VolumeIcon.icns"

TARGET_UUID=""
ICON_ARG=""
NEW_NAME="Omarchy"
REVERT=0
TMP_DIR=""

cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: bash scripts/brand-boot-picker.sh [options]

Options:
  --uuid <UUID>   Target APFS volume UUID (default: auto-detect single unsealed System
                  volume named "Aurora Alarm" or "Omarchy" in a <= 10 GB container).
  --icon <path>   Path to a custom .icns or .png icon file (default: download official
                  Omarchy icon.png and build a temporary .icns).
  --name <name>   Volume name to apply (default: Omarchy).
  --revert        Restore name to "Aurora Alarm" and icon from
                  ~/Downloads/aurora-original-VolumeIcon.icns.
  -h, --help      Show this help message.
EOF
}

build_icns_from_png() {
  local png_path="$1"
  local out_icns="$2"
  local iconset="$TMP_DIR/omarchy.iconset"
  mkdir -p "$iconset"
  sips -z 16 16     "$png_path" --out "$iconset/icon_16x16.png" >/dev/null
  sips -z 32 32     "$png_path" --out "$iconset/icon_16x16@2x.png" >/dev/null
  sips -z 32 32     "$png_path" --out "$iconset/icon_32x32.png" >/dev/null
  sips -z 64 64     "$png_path" --out "$iconset/icon_32x32@2x.png" >/dev/null
  sips -z 128 128   "$png_path" --out "$iconset/icon_128x128.png" >/dev/null
  sips -z 256 256   "$png_path" --out "$iconset/icon_128x128@2x.png" >/dev/null
  sips -z 256 256   "$png_path" --out "$iconset/icon_256x256.png" >/dev/null
  sips -z 512 512   "$png_path" --out "$iconset/icon_256x256@2x.png" >/dev/null
  sips -z 512 512   "$png_path" --out "$iconset/icon_512x512.png" >/dev/null
  sips -z 1024 1024 "$png_path" --out "$iconset/icon_512x512@2x.png" >/dev/null
  iconutil -c icns "$iconset" -o "$out_icns"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --uuid)
      [[ $# -ge 2 ]] || { echo "ERROR: --uuid requires a value." >&2; exit 1; }
      TARGET_UUID="$2"
      shift 2
      ;;
    --icon)
      [[ $# -ge 2 ]] || { echo "ERROR: --icon requires a path." >&2; exit 1; }
      ICON_ARG="$2"
      shift 2
      ;;
    --name)
      [[ $# -ge 2 ]] || { echo "ERROR: --name requires a value." >&2; exit 1; }
      NEW_NAME="$2"
      shift 2
      ;;
    --revert)
      REVERT=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$REVERT" -eq 1 ]]; then
  NEW_NAME="Aurora Alarm"
  ICON_SRC="$ICON_BAK"
  if [[ ! -f "$ICON_SRC" ]]; then
    echo "ERROR: Missing backup icon file: $ICON_SRC" >&2
    exit 1
  fi
else
  if [[ -n "$ICON_ARG" ]]; then
    if [[ ! -f "$ICON_ARG" ]]; then
      echo "ERROR: Missing icon file: $ICON_ARG" >&2
      exit 1
    fi
    if [[ "$ICON_ARG" == *.png || "$ICON_ARG" == *.PNG ]]; then
      TMP_DIR="$(mktemp -d /tmp/omarchy-icns.XXXXXX)"
      ICON_SRC="$TMP_DIR/omarchy.icns"
      echo "==> Building temporary .icns from $ICON_ARG..."
      build_icns_from_png "$ICON_ARG" "$ICON_SRC"
    else
      ICON_SRC="$ICON_ARG"
    fi
  else
    TMP_DIR="$(mktemp -d /tmp/omarchy-icns.XXXXXX)"
    TMP_PNG="$TMP_DIR/icon.png"
    ICON_SRC="$TMP_DIR/omarchy.icns"
    echo "==> Downloading Omarchy icon from $DEFAULT_ICON_URL..."
    if ! curl -fsSL "$DEFAULT_ICON_URL" -o "$TMP_PNG"; then
      echo "ERROR: Failed to download $DEFAULT_ICON_URL. Supply --icon <path> instead." >&2
      exit 1
    fi
    echo "==> Building temporary .icns..."
    build_icns_from_png "$TMP_PNG" "$ICON_SRC"
  fi
fi

VOL_INFO=$(diskutil apfs list -plist | python3 -c '
import plistlib, sys

target_uuid = sys.argv[1].strip().upper()
pl = plistlib.loads(sys.stdin.buffer.read())

matches = []
for c in pl.get("Containers", []):
    cap = int(c.get("CapacityCeiling") or 0)
    for v in c.get("Volumes", []):
        uuid = (v.get("APFSVolumeUUID") or "").upper()
        dev = v.get("DeviceIdentifier", "")
        name = v.get("Name", "")
        mnt = v.get("MountPoint") or ""
        roles = v.get("Roles") or []
        sealed = bool(v.get("Sealed", False))

        if target_uuid:
            if uuid == target_uuid:
                matches.append((dev, uuid, name, mnt, ",".join(roles), int(sealed), cap))
        else:
            if (
                not sealed
                and "System" in roles
                and name in ("Aurora Alarm", "Omarchy")
                and 0 < cap <= 10_000_000_000
                and mnt not in ("/", "/System/Volumes/Data")
            ):
                matches.append((dev, uuid, name, mnt, ",".join(roles), int(sealed), cap))

if not matches:
    if target_uuid:
        sys.stderr.write(f"ERROR: Could not find APFS volume UUID {target_uuid}.\n")
    else:
        sys.stderr.write(
            "ERROR: Could not auto-detect an unsealed APFS System volume named "
            "\"Aurora Alarm\" or \"Omarchy\" inside a <= 10 GB container.\n"
            "Inspect `diskutil apfs list` and re-run with --uuid <UUID>.\n"
        )
    sys.exit(1)

if len(matches) > 1:
    sys.stderr.write("ERROR: Multiple candidate APFS stub volumes found:\n")
    for dev, uuid, name, mnt, roles, sealed, cap in matches:
        sys.stderr.write(f"  - {dev}  UUID={uuid}  Name={name!r}  Roles={roles}  Container={cap / 1e9:.2f} GB\n")
    sys.stderr.write("Re-run with --uuid <UUID> to select one.\n")
    sys.exit(1)

dev, uuid, name, mnt, roles, sealed, cap = matches[0]
print(f"{dev}|{uuid}|{name}|{mnt}|{roles}|{sealed}|{cap}")
' "$TARGET_UUID")

IFS='|' read -r DEV FOUND_UUID CUR_NAME _CUR_MNT ROLES SEALED CAP <<< "$VOL_INFO"
CUR_MNT=$(diskutil info -plist "$DEV" | python3 -c 'import plistlib, sys; print(plistlib.loads(sys.stdin.buffer.read()).get("MountPoint", ""))')

if [[ -z "$DEV" || "$CUR_MNT" == "/" || "$CUR_MNT" == "/System/Volumes/Data" ]]; then
  echo "ERROR: Refusing to touch active macOS volume ($DEV, mount=$CUR_MNT)." >&2
  exit 1
fi
if [[ "$SEALED" != "0" ]]; then
  echo "ERROR: Volume $DEV ($CUR_NAME) is APFS-sealed. Aborting." >&2
  exit 1
fi
if (( CAP <= 0 || CAP > 10000000000 )); then
  echo "ERROR: Container capacity $CAP bytes exceeds 10 GB stub safety limit. Aborting." >&2
  exit 1
fi

echo "Target volume verified:"
echo "  Device    : $DEV (UUID $FOUND_UUID)"
echo "  Name      : $CUR_NAME -> $NEW_NAME"
echo "  Roles     : $ROLES (Sealed: No)"
echo "  Container : $((CAP / 1000000000)) GB"
echo "  Icon      : $ICON_SRC"
echo ""
echo "Enter your Mac login password once if asked:"
sudo -v

# Ensure mounted read-write
if [[ -z "$CUR_MNT" ]]; then
  sudo diskutil mount -mountOptions rw "$DEV"
else
  if ! sudo mount -u -w "$CUR_MNT" 2>/dev/null; then
    sudo diskutil unmount "$DEV" || sudo diskutil unmount force "$DEV"
    sudo diskutil mount -mountOptions rw "$DEV"
  fi
fi

MNT=$(diskutil info -plist "$DEV" | python3 -c 'import plistlib, sys; print(plistlib.loads(sys.stdin.buffer.read()).get("MountPoint", ""))')
if [[ -z "$MNT" || ! -d "$MNT" ]]; then
  echo "ERROR: Failed to obtain mount point for $DEV." >&2
  exit 1
fi

if [[ "$REVERT" -eq 0 && ! -f "$ICON_BAK" && -f "$MNT/.VolumeIcon.icns" ]]; then
  mkdir -p "$HOME/Downloads"
  sudo cp -f "$MNT/.VolumeIcon.icns" "$ICON_BAK"
  sudo chown "$(id -u):$(id -g)" "$ICON_BAK" 2>/dev/null || true
  echo "==> Backed up original icon to $ICON_BAK"
fi

echo "==> Applying .VolumeIcon.icns to $MNT..."
sudo cp -f "$ICON_SRC" "$MNT/.VolumeIcon.icns"
sudo chmod 644 "$MNT/.VolumeIcon.icns"
sudo chflags hidden "$MNT/.VolumeIcon.icns"
if command -v SetFile >/dev/null 2>&1; then
  sudo SetFile -a C "$MNT"
else
  echo "NOTE: SetFile not found; set custom icon via Finder Get Info (Cmd+I) if needed."
fi

if [[ "$CUR_NAME" != "$NEW_NAME" ]]; then
  echo "==> Renaming $DEV ($CUR_NAME) -> $NEW_NAME..."
  sudo diskutil rename "$DEV" "$NEW_NAME"
fi

echo "==> Remounting $DEV cleanly..."
sudo diskutil unmount "$DEV" || sudo diskutil unmount force "$DEV"
sudo diskutil mount "$DEV"

FINAL_MNT=$(diskutil info -plist "$DEV" | python3 -c 'import plistlib, sys; print(plistlib.loads(sys.stdin.buffer.read()).get("MountPoint", ""))')
echo ""
echo "Done! $DEV is now named '$NEW_NAME' (mounted at ${FINAL_MNT:-unmounted})."
if [[ -n "$FINAL_MNT" ]]; then
  ls -laO "$FINAL_MNT/.VolumeIcon.icns" 2>/dev/null || true
fi
