#!/usr/bin/env bash
# Secret-free diagnostic log collector for Aurora Arch Linux ARM / Omarchy on Apple Silicon.
# Archives logs into /boot/efi/logs/logs-<timestamp>.tar.gz (rotating to keep the 2 newest)
# with a 25 MiB free-space guard so the EFI partition never fills up and breaks kernel updates.
#
# Usage:
#   sudo bash /boot/efi/g.sh [--quiet]
#   sudo bash /boot/efi/g.sh --auto
#   sudo bash /boot/efi/g.sh --unauto
set -u
shopt -s nullglob

INSTALL_BIN="/usr/local/sbin/omarchy-dump-logs"
SERVICE_FILE="/etc/systemd/system/omarchy-dump-logs.service"
EFI_DIR="/boot/efi"
LOG_DIR="$EFI_DIR/logs"
MIN_FREE_MB=25
MAX_ARCHIVE_BYTES=26214400
KEEP_COUNT=2

MODE="dump"
QUIET=0

usage() {
  cat <<'EOF'
Usage: sudo bash /boot/efi/g.sh [options]

Collects secret-free Linux diagnostics into /boot/efi/logs/logs-<TS>.tar.gz
and keeps only the 2 newest archives. Aborts if /boot/efi has < 25 MiB free.

Options:
  --auto      Install systemd shutdown service and dump logs immediately.
  --unauto    Disable and remove the systemd shutdown service, then exit.
  --quiet     Suppress informational output and exit 0 on space-guard skip.
  -h, --help  Show this help message.
EOF
}

log_info() {
  if [[ "$QUIET" -eq 0 ]]; then
    printf '%s\n' "$*"
  fi
}

log_warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

for arg in "$@"; do
  case "$arg" in
    --auto) MODE="auto" ;;
    --unauto) MODE="unauto" ;;
    --quiet) QUIET=1 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'ERROR: Unknown option: %s\n' "$arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$(uname -s 2>/dev/null || true)" != "Linux" ]]; then
  printf 'ERROR: Run this script inside Linux.\n' >&2
  exit 1
fi

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  printf 'Run with: sudo bash /boot/efi/g.sh\n' >&2
  exit 1
fi

if [[ "$MODE" == "unauto" ]]; then
  systemctl disable omarchy-dump-logs.service >/dev/null 2>&1 || true
  rm -f "$SERVICE_FILE" "$INSTALL_BIN" || true
  systemctl daemon-reload >/dev/null 2>&1 || true
  log_info "Removed omarchy-dump-logs shutdown service and $INSTALL_BIN."
  exit 0
fi

if [[ "$MODE" == "auto" ]]; then
  SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || realpath "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
  mkdir -p /usr/local/sbin || true
  if [[ "$SELF_PATH" != "$INSTALL_BIN" ]]; then
    install -m 0755 "$SELF_PATH" "$INSTALL_BIN" || {
      printf 'ERROR: Failed to install %s\n' "$INSTALL_BIN" >&2
      exit 1
    }
  else
    chmod 0755 "$INSTALL_BIN" || true
  fi

  cat > "$SERVICE_FILE" <<'EOF'
[Unit]
Description=Dump secret-free Omarchy diagnostic logs to /boot/efi/logs on shutdown
DefaultDependencies=no
Before=shutdown.target reboot.target halt.target
RequiresMountsFor=/boot/efi

[Service]
Type=oneshot
TimeoutStartSec=20
ExecStart=/usr/local/sbin/omarchy-dump-logs --quiet

[Install]
WantedBy=shutdown.target reboot.target halt.target
EOF
  chmod 0644 "$SERVICE_FILE" || true

  systemctl daemon-reload && systemctl enable omarchy-dump-logs.service || {
    printf 'ERROR: Failed to enable omarchy-dump-logs.service\n' >&2
    exit 1
  }
  log_info "Installed and enabled omarchy-dump-logs.service."
fi

if [[ ! -d "$EFI_DIR" ]]; then
  log_warn "$EFI_DIR does not exist; aborting log dump."
  [[ "$QUIET" -eq 1 ]] && exit 0
  exit 1
fi

AVAIL_MB=$(df -BM --output=avail "$EFI_DIR" 2>/dev/null | tail -n1 | tr -dc '0-9')
if [[ -z "$AVAIL_MB" ]] || (( 10#$AVAIL_MB < MIN_FREE_MB )); then
  log_warn "$EFI_DIR has ${AVAIL_MB:-0} MiB free (< ${MIN_FREE_MB} MiB required); skipping log dump."
  [[ "$QUIET" -eq 1 ]] && exit 0
  exit 1
fi

STAGE_DIR="$(mktemp -d /tmp/omarchy-logs.XXXXXX)" || {
  printf 'ERROR: Failed to create temporary staging directory.\n' >&2
  exit 1
}
cleanup() {
  rm -rf "$STAGE_DIR" 2>/dev/null || true
}
trap cleanup EXIT

section() {
  printf '\n=== %s ===\n' "$1"
}

dump_file_if_readable() {
  local path="$1"
  section "$path"
  if [[ -r "$path" ]]; then
    cat "$path" 2>&1 || true
  else
    printf '(missing or unreadable)\n'
  fi
}

# ---------------------------------------------------------------------------
# Collect secret-free diagnostics (never read shadow, iwd/*.psk, ssh, NM
# system-connections, browser profiles, or environment secrets).
# ---------------------------------------------------------------------------

{
  section "uname -a"
  uname -a 2>&1 || true
  section "date"
  date 2>&1 || true
  section "uptime"
  uptime 2>&1 || true
  section "df -h"
  df -h 2>&1 || true
  section "btrfs filesystem df /"
  btrfs filesystem df / 2>&1 || true
  section "lsblk -f"
  lsblk -f 2>&1 || true
  section "free -h"
  free -h 2>&1 || true
  section "/proc/cmdline"
  cat /proc/cmdline 2>&1 || true
} > "$STAGE_DIR/sysinfo.txt"

{
  section "systemctl --failed"
  systemctl --failed --no-pager 2>&1 || true
  section "systemctl status (core services)"
  systemctl status greetd iwd NetworkManager aurora-wifi-mac omarchy-wifi-resume-fix --no-pager 2>&1 || true
} > "$STAGE_DIR/systemd.txt"

journalctl -b -1 --no-pager -n 4000 > "$STAGE_DIR/journal-prev-full.log" 2>&1 || true
journalctl -b --no-pager -n 2000 > "$STAGE_DIR/journal-curr-full.log" 2>&1 || true
journalctl --list-boots --no-pager > "$STAGE_DIR/journal-boots.txt" 2>&1 || true

{
  section "journalctl -k -b -1 -n 1000"
  journalctl -k -b -1 --no-pager -n 1000 2>&1 || true
  section "dmesg -T"
  dmesg -T 2>&1 || true
} > "$STAGE_DIR/dmesg.log"

coredumpctl list --no-pager > "$STAGE_DIR/coredumps.txt" 2>&1 || true

if [[ -d /sys/fs/pstore ]]; then
  pstore_entries=(/sys/fs/pstore/*)
  if (( ${#pstore_entries[@]} > 0 )); then
    mkdir -p "$STAGE_DIR/pstore" || true
    cp -a "${pstore_entries[@]}" "$STAGE_DIR/pstore/" 2>/dev/null || true
  fi
fi

tail -n 1000 /var/log/pacman.log > "$STAGE_DIR/pacman-tail.log" 2>&1 || true

{
  section "pacman db.lck"
  ls -la /var/lib/pacman/db.lck 2>&1 || true
  section "pacman -Q (key packages)"
  pacman -Q hyprland hyprgraphics aquamarine quickshell mesa-aurora vulkan-aurora linux-aurora omarchy omarchy-mac greetd iwd 2>&1 || true
  section "pacman -Qk (non-zero missing)"
  (pacman -Qk 2>&1 | grep -v '0 missing files' | head -n 200) || true
} > "$STAGE_DIR/pacman-state.txt"

{
  section "ldd /usr/bin/Hyprland"
  ldd /usr/bin/Hyprland 2>&1 || true
  section "libhyprgraphics"
  hypr_libs=(/usr/lib/libhyprgraphics*)
  if (( ${#hypr_libs[@]} > 0 )); then
    ls -lad "${hypr_libs[@]}" 2>&1 || true
  else
    printf '(none)\n'
  fi

  hypr_candidates=(/run/user/*/hypr/*/*.log /tmp/hypr/*/*.log /home/*/.cache/hyprland/*)
  hypr_logs=()
  if (( ${#hypr_candidates[@]} > 0 )); then
    while IFS= read -r f; do
      [[ -n "$f" ]] && hypr_logs+=("$f")
    done < <(ls -1dt "${hypr_candidates[@]}" 2>/dev/null | head -n 6 || true)
  fi

  if (( ${#hypr_logs[@]} == 0 )); then
    section "Hyprland logs"
    printf '(no Hyprland logs found)\n'
  else
    for f in "${hypr_logs[@]}"; do
      [[ -f "$f" ]] || continue
      section "tail -n 300 $f"
      tail -n 300 "$f" 2>&1 || true
    done
  fi
} > "$STAGE_DIR/hyprland.txt"

{
  dump_file_if_readable "/etc/greetd/config.toml"
  section "ls -la /home/*/omarchy-*.log"
  omarchy_logs=(/home/*/omarchy-*.log)
  if (( ${#omarchy_logs[@]} > 0 )); then
    ls -lad "${omarchy_logs[@]}" 2>&1 || true
  else
    printf '(none)\n'
  fi
  for f in /home/*/omarchy-offline-upgrade.log /home/*/omarchy-skipped-pkgs.log; do
    [[ -f "$f" ]] || continue
    section "tail -n 300 $f"
    tail -n 300 "$f" 2>&1 || true
  done
} > "$STAGE_DIR/greetd-omarchy.txt"

{
  dump_file_if_readable "/etc/fstab"
  dump_file_if_readable "/etc/pacman.conf"
  dump_file_if_readable "/etc/default/grub"
  mkinit_files=(/etc/mkinitcpio.conf.d/*)
  if (( ${#mkinit_files[@]} == 0 )); then
    section "/etc/mkinitcpio.conf.d/*"
    printf '(none)\n'
  else
    for f in "${mkinit_files[@]}"; do
      [[ -f "$f" ]] || continue
      dump_file_if_readable "$f"
    done
  fi
} > "$STAGE_DIR/config.txt"

{
  section "ip -brief link show"
  ip -brief link show 2>&1 || true
  dump_file_if_readable "/etc/aurora-wifi-mac"
  dump_file_if_readable "/etc/aurora-wifi-mac-hw"
  dump_file_if_readable "/etc/systemd/network/10-aurora-wifi-mac.link"
  dump_file_if_readable "/etc/iwd/main.conf"
} > "$STAGE_DIR/wifi.txt"

ls -laht /var/log > "$STAGE_DIR/var-log-list.txt" 2>&1 || true

# ---------------------------------------------------------------------------
# Archive, size-check, rotate to 2 newest, and record latest.txt
# ---------------------------------------------------------------------------
mkdir -p "$LOG_DIR" || {
  printf 'ERROR: Failed to create %s\n' "$LOG_DIR" >&2
  exit 1
}

TS="$(date +%Y%m%d-%H%M%S)"
ARCHIVE_NAME="logs-${TS}.tar.gz"
ARCHIVE_PATH="$LOG_DIR/$ARCHIVE_NAME"

if ! tar -czf "$ARCHIVE_PATH" -C "$STAGE_DIR" . 2>/dev/null; then
  rm -f "$ARCHIVE_PATH" 2>/dev/null || true
  printf 'ERROR: Failed to create archive %s\n' "$ARCHIVE_PATH" >&2
  exit 1
fi

ARCHIVE_BYTES="$(stat -c%s "$ARCHIVE_PATH" 2>/dev/null || wc -c < "$ARCHIVE_PATH" 2>/dev/null | tr -dc '0-9')"
if [[ -n "$ARCHIVE_BYTES" ]] && (( 10#$ARCHIVE_BYTES > MAX_ARCHIVE_BYTES )); then
  rm -f "$ARCHIVE_PATH" 2>/dev/null || true
  log_warn "Archive $ARCHIVE_NAME exceeded 25 MiB (${ARCHIVE_BYTES} bytes); deleted and aborted."
  [[ "$QUIET" -eq 1 ]] && exit 0
  exit 1
fi

removed_count=0
all_archives=("$LOG_DIR"/logs-*.tar.gz)
if (( ${#all_archives[@]} > KEEP_COUNT )); then
  while IFS= read -r old_archive; do
    [[ -n "$old_archive" ]] || continue
    rm -f "$old_archive" 2>/dev/null || true
    removed_count=$((removed_count + 1))
  done < <(ls -1t "${all_archives[@]}" 2>/dev/null | tail -n +"$((KEEP_COUNT + 1))" || true)
fi

printf '%s\n' "$ARCHIVE_NAME" > "$LOG_DIR/latest.txt" || true
sync || true

log_info "Saved $ARCHIVE_PATH (${ARCHIVE_BYTES:-0} bytes; pruned $removed_count old archive(s))."
