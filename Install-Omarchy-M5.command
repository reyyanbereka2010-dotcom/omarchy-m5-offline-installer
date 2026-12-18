#!/usr/bin/env bash
# All-in-one reusable macOS launcher for offline Omarchy 4.6.1 on Aurora Arch Linux ARM (MacBook Pro M5 / J704).
# Reuses $BUNDLE_DIR (or ./Omarchy-Offline-Full or $HOME/Downloads/Omarchy-Offline-Full) without duplicating packages.
# Double-click in Finder or run: bash ./Install-Omarchy-M5.command [--prepare [--repack] | --finish | --cleanup | --brand | --unbrand | --status | --mac <addr>]
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Run this launcher on macOS." >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$SCRIPT_DIR/scripts"

if [[ -n "${BUNDLE_DIR:-}" ]]; then
  SRC_DIR="$BUNDLE_DIR"
elif [[ -d "$SCRIPT_DIR/Omarchy-Offline-Full" ]]; then
  SRC_DIR="$SCRIPT_DIR/Omarchy-Offline-Full"
else
  SRC_DIR="$HOME/Downloads/Omarchy-Offline-Full"
fi

MAKE_SCRIPT="$SCRIPTS_DIR/make-transfer-partition.sh"
REMOVE_SCRIPT="$SCRIPTS_DIR/remove-transfer-partition.sh"
BRAND_SCRIPT="$SCRIPTS_DIR/brand-boot-picker.sh"
AURORA_DMG="$HOME/Downloads/Aurora-Installer-0.2.0.dmg"
VOL_LABEL="OMARCHYOFF"
VOL_PATH="/Volumes/$VOL_LABEL"

MAC_REGEX='^([0-9a-f]{2}:){5}[0-9a-f]{2}$'

usage() {
  cat <<'EOF'
Usage: Install-Omarchy-M5.command [options]

With no arguments, opens the interactive menu.

Environment:
  BUNDLE_DIR      Path to the Omarchy-Offline-Full directory
                  (default: ./Omarchy-Offline-Full if present, else ~/Downloads/Omarchy-Offline-Full).

Options:
  --prepare       Prepare or refresh /Volumes/OMARCHYOFF (reuses intact omarchy-offline.tar).
  --repack        Use with --prepare to force repacking omarchy-offline.tar via make-transfer-partition.sh.
  --finish        Refresh scripts & Wi-Fi MAC files on /Volumes/OMARCHYOFF for [6/9]-[9/9] finish-only (no sudo/repack).
  --cleanup       Run remove-transfer-partition.sh to delete OMARCHYOFF and reclaim APFS space.
  --brand         Run brand-boot-picker.sh to brand the Startup Manager volume as "Omarchy".
  --unbrand       Run brand-boot-picker.sh --revert to restore "Aurora Alarm".
  --status        Show bundle, Wi-Fi MAC, OMARCHYOFF, latest logs, and disk0 layout (read-only, no sudo).
  --mac <addr>    Override target Wi-Fi MAC (combine with --prepare/--finish, or run alone to update wifi-mac.txt).
  -h, --help      Show this help message.
EOF
}

resolve_install_script() {
  if [[ -f "$SCRIPTS_DIR/install-offline.sh" ]]; then
    printf '%s\n' "$SCRIPTS_DIR/install-offline.sh"
  elif [[ -f "$SRC_DIR/install-offline.sh" ]]; then
    printf '%s\n' "$SRC_DIR/install-offline.sh"
  else
    return 1
  fi
}

validate_mac() {
  local raw="${1:-}"
  local mac
  mac="$(printf '%s' "$raw" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  [[ "$mac" =~ $MAC_REGEX ]] || return 1
  [[ "$mac" != "00:00:00:00:00:00" && "$mac" != "ff:ff:ff:ff:ff:ff" ]] || return 1
  local first_octet="${mac%%:*}"
  (( (16#$first_octet & 1) == 0 )) || return 1
  printf '%s\n' "$mac"
}

detect_active_mac() {
  local raw norm
  raw="$(ifconfig en0 2>/dev/null | awk '/^[[:space:]]*ether /{print $2; exit}' || true)"
  if norm="$(validate_mac "$raw" 2>/dev/null)"; then
    printf '%s\n' "$norm"
  fi
}

detect_hw_mac() {
  local raw norm
  raw="$(networksetup -getmacaddress Wi-Fi 2>/dev/null | grep -Eo '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}' | head -n1 || true)"
  if [[ -z "$raw" ]]; then
    raw="$(networksetup -getmacaddress en0 2>/dev/null | grep -Eo '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}' | head -n1 || true)"
  fi
  if norm="$(validate_mac "$raw" 2>/dev/null)"; then
    printf '%s\n' "$norm"
  fi
}

is_vol_mounted() {
  [[ -d "$VOL_PATH" ]] || return 1
  local mnt
  mnt="$(df "$VOL_PATH" 2>/dev/null | awk 'NR==2 {print $NF}' || true)"
  [[ "$mnt" == "$VOL_PATH" ]]
}

extract_heredoc() {
  local name="$1"
  local dest="$2"
  python3 - "$MAKE_SCRIPT" "$name" "$dest" <<'PY'
import sys
from pathlib import Path

script_path = Path(sys.argv[1])
name = sys.argv[2]
dest = Path(sys.argv[3])
marker = f'cat > "$VOL_PATH/{name}" <<\'EOF\''
lines = script_path.read_text().splitlines(keepends=True)

start = None
for i, line in enumerate(lines):
    if line.rstrip("\r\n") == marker:
        start = i + 1
        break
if start is None:
    sys.stderr.write(f"ERROR: Could not find heredoc marker for {name} in {script_path}\n")
    sys.exit(1)

out = []
found_end = False
for line in lines[start:]:
    if line.rstrip("\r\n") == "EOF":
        found_end = True
        break
    out.append(line)
if not found_end:
    sys.stderr.write(f"ERROR: Unterminated heredoc for {name} in {script_path}\n")
    sys.exit(1)

dest.write_text("".join(out))
PY
}

write_mac_files() {
  local target_mac="$1"
  local hw_mac="$2"
  if [[ -n "$target_mac" ]]; then
    printf '%s\n' "$target_mac" > "$VOL_PATH/wifi-mac.txt"
  else
    rm -f "$VOL_PATH/wifi-mac.txt"
  fi
  if [[ -n "$hw_mac" ]]; then
    printf '%s\n' "$hw_mac" > "$VOL_PATH/wifi-mac-hw.txt"
  else
    rm -f "$VOL_PATH/wifi-mac-hw.txt"
  fi
}

refresh_scripts_and_mac() {
  local target_mac="$1"
  local hw_mac="$2"
  local install_src
  if ! install_src="$(resolve_install_script)"; then
    echo "ERROR: Missing install-offline.sh in $SCRIPTS_DIR or $SRC_DIR" >&2
    exit 1
  fi
  if [[ ! -f "$MAKE_SCRIPT" ]]; then
    echo "ERROR: Missing $MAKE_SCRIPT" >&2
    exit 1
  fi
  cp -f "$install_src" "$VOL_PATH/install-offline.sh"
  extract_heredoc "run.sh" "$VOL_PATH/run.sh"
  extract_heredoc "finish.sh" "$VOL_PATH/finish.sh"
  write_mac_files "$target_mac" "$hw_mac"
  chmod +x "$VOL_PATH/install-offline.sh" "$VOL_PATH/run.sh" "$VOL_PATH/finish.sh" 2>/dev/null || true
  sync
}

print_notes() {
  echo ""
  echo "Notes:"
  echo "  - Full Linux wipe: On Apple Silicon Macs, if you delete the Linux partitions,"
  echo "    run Aurora-Installer-0.2.0.dmg once first to restore the Apple-blessed Linux"
  echo "    base, then run this launcher to install offline Omarchy."
  if [[ -f "$AURORA_DMG" ]]; then
    echo "    (Found: $AURORA_DMG)"
  fi
  echo "  - Boot picker branding: Use --brand (or menu option 6) to optionally rename"
  echo "    the unsealed Aurora Alarm stub volume to 'Omarchy' and apply its icon."
  echo "    Use --unbrand to revert."
}

print_linux_commands() {
  local mode="$1"
  local target_mac="$2"
  echo ""
  echo "=================================================================="
  echo " OMARCHYOFF READY ($VOL_PATH)"
  echo "   Target Wi-Fi MAC : ${target_mac:-not set (hardware default will be kept)}"
  echo "=================================================================="
  if [[ "$mode" == "finish" ]]; then
    echo "Reboot into Linux and run (finish-only [6/9]-[9/9]):"
    echo "  sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/finish.sh"
  else
    echo "Reboot into Linux and run (full offline install):"
    echo "  sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/run.sh"
    echo ""
    echo "Or, if packages are already installed and you only need [6/9]-[9/9]:"
    echo "  sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/finish.sh"
  fi
  print_notes
  echo "=================================================================="
}

do_prepare() {
  local target_mac="$1"
  local hw_mac="$2"
  local repack="$3"

  if [[ ! -d "$SRC_DIR/pkgs" ]]; then
    echo "ERROR: Incomplete offline bundle at $SRC_DIR (missing pkgs/)" >&2
    exit 1
  fi
  if ! resolve_install_script >/dev/null; then
    echo "ERROR: Missing install-offline.sh in $SCRIPTS_DIR or $SRC_DIR" >&2
    exit 1
  fi
  if [[ ! -f "$MAKE_SCRIPT" ]]; then
    echo "ERROR: Missing $MAKE_SCRIPT" >&2
    exit 1
  fi

  local need_make=0
  if [[ "$repack" -eq 1 ]]; then
    need_make=1
  elif ! is_vol_mounted; then
    need_make=1
  elif [[ ! -f "$VOL_PATH/omarchy-offline.tar" || ! -f "$VOL_PATH/omarchy-offline.tar.sha256" ]]; then
    need_make=1
  else
    echo "==> Checking existing $VOL_PATH/omarchy-offline.tar integrity..."
    if ! (cd "$VOL_PATH" && shasum -a 256 -c omarchy-offline.tar.sha256 >/dev/null 2>&1); then
      echo "==> Checksum mismatch; will repack via make-transfer-partition.sh."
      need_make=1
    fi
  fi

  if [[ "$need_make" -eq 1 ]]; then
    BUNDLE_DIR="$SRC_DIR" bash "$MAKE_SCRIPT"
    write_mac_files "$target_mac" "$hw_mac"
    sync
  else
    echo "==> Reusing intact $VOL_PATH/omarchy-offline.tar (no repack, no sudo)."
    echo "==> Refreshing install-offline.sh, run.sh, finish.sh, and Wi-Fi MAC files..."
    refresh_scripts_and_mac "$target_mac" "$hw_mac"
  fi

  print_linux_commands "prepare" "$target_mac"
}

do_finish() {
  local target_mac="$1"
  local hw_mac="$2"

  if ! is_vol_mounted; then
    echo "ERROR: $VOL_PATH is not mounted. Run --prepare first to mount/create it." >&2
    exit 1
  fi
  echo "==> Refreshing scripts and Wi-Fi MAC files on $VOL_PATH (no sudo, no repack)..."
  refresh_scripts_and_mac "$target_mac" "$hw_mac"
  print_linux_commands "finish" "$target_mac"
}

do_cleanup() {
  if [[ ! -f "$REMOVE_SCRIPT" ]]; then
    echo "ERROR: Missing $REMOVE_SCRIPT" >&2
    exit 1
  fi
  bash "$REMOVE_SCRIPT"
}

do_brand() {
  local revert="$1"
  if [[ ! -f "$BRAND_SCRIPT" ]]; then
    echo "ERROR: Missing $BRAND_SCRIPT" >&2
    exit 1
  fi
  if [[ "$revert" -eq 1 ]]; then
    bash "$BRAND_SCRIPT" --revert
  else
    bash "$BRAND_SCRIPT"
  fi
}

do_status() {
  local active_mac hw_mac pkg_count install_src=""
  active_mac="$(detect_active_mac)"
  hw_mac="$(detect_hw_mac)"
  install_src="$(resolve_install_script 2>/dev/null || true)"

  echo "=== Omarchy M5 Offline Installer Status ==="
  echo "Repo dir        : $SCRIPT_DIR"
  echo "Bundle dir      : $SRC_DIR"
  if [[ -d "$SRC_DIR/pkgs" ]]; then
    pkg_count="$(find "$SRC_DIR/pkgs" -maxdepth 1 -type f \( -name '*.pkg.tar.xz' -o -name '*.pkg.tar.zst' \) 2>/dev/null | wc -l | tr -d ' ')"
    echo "Bundle packages : $pkg_count"
  else
    echo "Bundle packages : MISSING"
  fi
  if [[ -n "$install_src" ]]; then
    echo "install-offline : $(stat -f%z "$install_src") bytes ($install_src)"
  else
    echo "install-offline : MISSING"
  fi
  echo "Aurora DMG      : $(test -f "$AURORA_DMG" && echo "$AURORA_DMG" || echo "not found")"
  echo ""
  echo "=== Wi-Fi MAC Addresses ==="
  echo "macOS en0 active: ${active_mac:-not detected}"
  echo "macOS hardware  : ${hw_mac:-not detected}"
  if is_vol_mounted; then
    echo "OMARCHYOFF mac  : $(tr -d '[:space:]' < "$VOL_PATH/wifi-mac.txt" 2>/dev/null || echo 'not set')"
    echo "OMARCHYOFF hw   : $(tr -d '[:space:]' < "$VOL_PATH/wifi-mac-hw.txt" 2>/dev/null || echo 'not set')"
  fi

  echo ""
  echo "=== Transfer Partition ($VOL_LABEL) ==="
  if is_vol_mounted; then
    echo "Mount status    : MOUNTED at $VOL_PATH"
    df -h "$VOL_PATH" | awk 'NR==2 {printf "Space           : %s used / %s total (%s free)\n", $3, $2, $4}'
    if [[ -f "$VOL_PATH/omarchy-offline.tar" ]]; then
      echo "Archive         : $(stat -f%z "$VOL_PATH/omarchy-offline.tar") bytes (omarchy-offline.tar)"
    else
      echo "Archive         : MISSING"
    fi
    if [[ -f "$VOL_PATH/omarchy-offline.tar.sha256" ]]; then
      echo "Checksum file   : present ($(stat -f%z "$VOL_PATH/omarchy-offline.tar.sha256") bytes; verified during --prepare)"
    else
      echo "Checksum file   : MISSING"
    fi
    if [[ -n "$install_src" && -f "$VOL_PATH/install-offline.sh" ]] && cmp -s "$install_src" "$VOL_PATH/install-offline.sh"; then
      echo "install-offline : in sync"
    else
      echo "install-offline : out of sync or missing"
    fi
    local tmp_cmp
    tmp_cmp="$(mktemp)"
    for sname in run.sh finish.sh; do
      if [[ -f "$VOL_PATH/$sname" && -f "$MAKE_SCRIPT" ]] && extract_heredoc "$sname" "$tmp_cmp" 2>/dev/null && cmp -s "$tmp_cmp" "$VOL_PATH/$sname"; then
        printf "%-15s : in sync\n" "$sname"
      else
        printf "%-15s : out of sync or missing\n" "$sname"
      fi
    done
    rm -f "$tmp_cmp"

    echo ""
    echo "=== Latest Logs on $VOL_LABEL ==="
    if ls -1 "$VOL_PATH"/*.log >/dev/null 2>&1; then
      ls -lt "$VOL_PATH"/*.log | head -n 5
      if [[ -f "$VOL_PATH/last-install.log" ]]; then
        echo "--- tail last-install.log ---"
        tail -n 5 "$VOL_PATH/last-install.log" 2>/dev/null || true
      fi
    else
      echo "No log files yet."
    fi
  else
    echo "Mount status    : NOT MOUNTED"
  fi

  echo ""
  echo "=== Disk Layout (disk0, read-only) ==="
  diskutil list disk0 2>/dev/null || echo "diskutil unavailable"
}

run_menu() {
  local target_mac hw_mac
  target_mac="$(detect_active_mac)"
  hw_mac="$(detect_hw_mac)"

  while true; do
    echo ""
    echo "=================================================================="
    echo " Omarchy 4.6.1 Offline Installer Launcher (MacBook Pro M5)"
    echo "=================================================================="
    echo "  Bundle   : $SRC_DIR"
    echo "  Target   : $VOL_PATH ($(is_vol_mounted && echo 'mounted' || echo 'not mounted'))"
    echo "  Wi-Fi MAC: ${target_mac:-not detected} (hw: ${hw_mac:-not detected})"
    echo ""
    echo "  1) Prepare / refresh OMARCHYOFF (full install; reuses intact tar)"
    echo "  2) Refresh for Finish-only ([6/9]-[9/9], MAC & boot branding)"
    echo "  3) Force repack omarchy-offline.tar + refresh scripts"
    echo "  4) Show status (disk0, OMARCHYOFF, MAC, logs)"
    echo "  5) Cleanup: delete OMARCHYOFF & reclaim macOS space"
    echo "  6) Brand Startup Manager boot picker as 'Omarchy'"
    echo "  7) Revert Startup Manager boot picker to 'Aurora Alarm'"
    echo "  8) Change target Wi-Fi MAC for this session"
    echo "  9) Quit"
    echo ""
    print_notes
    echo ""
    read -r -p "Choose [1-9]: " choice || break
    case "$choice" in
      1) do_prepare "$target_mac" "$hw_mac" 0 ;;
      2) do_finish "$target_mac" "$hw_mac" ;;
      3) do_prepare "$target_mac" "$hw_mac" 1 ;;
      4) do_status ;;
      5) do_cleanup ;;
      6) do_brand 0 ;;
      7) do_brand 1 ;;
      8)
        read -r -p "Enter unicast Wi-Fi MAC (e.g. 02:11:22:33:44:55, blank to clear): " custom_mac || true
        if [[ -z "${custom_mac// /}" ]]; then
          target_mac=""
          echo "Cleared target Wi-Fi MAC (hardware default will be kept)."
          if is_vol_mounted; then
            write_mac_files "$target_mac" "$hw_mac"
            sync
            echo "Removed $VOL_PATH/wifi-mac.txt"
          fi
        elif norm="$(validate_mac "$custom_mac" 2>/dev/null)"; then
          target_mac="$norm"
          echo "Target Wi-Fi MAC set to: $target_mac"
          if is_vol_mounted; then
            write_mac_files "$target_mac" "$hw_mac"
            sync
            echo "Updated $VOL_PATH/wifi-mac.txt"
          fi
        else
          echo "ERROR: Invalid unicast MAC address: '$custom_mac'" >&2
        fi
        ;;
      9|q|Q)
        echo "Bye!"
        break
        ;;
      *)
        echo "Invalid choice: '$choice'"
        ;;
    esac
  done
}

ACTION=""
REPACK=0
CUSTOM_MAC=""

if [[ $# -eq 0 ]]; then
  run_menu
  exit 0
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prepare) ACTION="prepare"; shift ;;
    --repack) REPACK=1; shift ;;
    --finish) ACTION="finish"; shift ;;
    --cleanup) ACTION="cleanup"; shift ;;
    --brand) ACTION="brand"; shift ;;
    --unbrand) ACTION="unbrand"; shift ;;
    --status) ACTION="status"; shift ;;
    --mac)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --mac requires an address argument." >&2
        exit 1
      fi
      if ! CUSTOM_MAC="$(validate_mac "$2" 2>/dev/null)"; then
        echo "ERROR: Invalid unicast MAC address: '$2'" >&2
        exit 1
      fi
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

HW_MAC="$(detect_hw_mac)"
TARGET_MAC="${CUSTOM_MAC:-$(detect_active_mac)}"

case "$ACTION" in
  prepare)
    do_prepare "$TARGET_MAC" "$HW_MAC" "$REPACK"
    ;;
  finish)
    do_finish "$TARGET_MAC" "$HW_MAC"
    ;;
  cleanup)
    do_cleanup
    ;;
  brand)
    do_brand 0
    ;;
  unbrand)
    do_brand 1
    ;;
  status)
    do_status
    ;;
  "")
    if [[ -n "$CUSTOM_MAC" ]]; then
      if ! is_vol_mounted; then
        echo "ERROR: $VOL_PATH is not mounted. Run with --prepare --mac $CUSTOM_MAC." >&2
        exit 1
      fi
      write_mac_files "$TARGET_MAC" "$HW_MAC"
      sync
      echo "Updated $VOL_PATH/wifi-mac.txt -> $TARGET_MAC"
    elif [[ "$REPACK" -eq 1 ]]; then
      do_prepare "$TARGET_MAC" "$HW_MAC" 1
    else
      usage
      exit 1
    fi
    ;;
esac
