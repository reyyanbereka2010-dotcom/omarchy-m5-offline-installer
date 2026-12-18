#!/usr/bin/env bash
# 100% OFFLINE (ZERO WI-FI) Full 1:1 Official Omarchy 4.6.1 + Extras + Wi-Fi MAC Installer
# for Aurora Arch Linux ARM (MacBook Pro M5 / J704).
# Strictly preserves Aurora's working M5 kernel (linux-aurora), bootloader, and disk partitions.
OMARCHY_SKIP_PACKAGES="${OMARCHY_SKIP_PACKAGES:-0}"
for arg in "$@"; do
  case "$arg" in
    --finish) OMARCHY_SKIP_PACKAGES=1 ;;
  esac
done
export OMARCHY_SKIP_PACKAGES

set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]] || [[ "$(uname -m)" != "aarch64" ]]; then
  echo "ERROR: Run this script inside Arch Linux ARM (aarch64) on your Mac." >&2
  exit 1
fi

OFFLINE_SRC_DIR="${OFFLINE_SRC_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"
export OFFLINE_SRC_DIR

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    SELF_SRC="$OFFLINE_SRC_DIR/$(basename -- "${BASH_SOURCE[0]}")"
    TMP_SELF="$(mktemp /tmp/install-offline.XXXXXX.sh)"
    cp -f "$SELF_SRC" "$TMP_SELF"
    chown "$SUDO_USER:$SUDO_USER" "$TMP_SELF"
    chmod +x "$TMP_SELF"
    exec su - "$SUDO_USER" -c "OFFLINE_SRC_DIR=$(printf '%q' "$OFFLINE_SRC_DIR") OMARCHY_SKIP_PACKAGES=$(printf '%q' "$OMARCHY_SKIP_PACKAGES") OMARCHY_WIFI_MAC=$(printf '%q' "${OMARCHY_WIFI_MAC:-}") OMARCHY_WIFI_MAC_HW=$(printf '%q' "${OMARCHY_WIFI_MAC_HW:-}") bash $(printf '%q' "$TMP_SELF")"
  fi
  echo "ERROR: Log in as your normal user and run with sudo (e.g. sudo bash /mnt/usb/Omarchy-Offline-Full/install-offline.sh), not directly as root." >&2
  exit 1
fi

USER="${USER:-$(id -un)}"

if ! command -v sudo >/dev/null 2>&1; then
  echo "ERROR: sudo is required." >&2
  exit 1
fi

if [[ "${OMARCHY_OFFLINE_LOGGED:-0}" != "1" ]]; then
  export OMARCHY_OFFLINE_LOGGED=1
  LOG_FILE="$HOME/omarchy-offline-upgrade.log"
  : > "$LOG_FILE"
  exec > >(tee -a "$LOG_FILE") 2>&1
fi

echo "==> [1/9] Running offline pre-flight checks..."
if [[ -f /var/lib/pacman/db.lck ]]; then
  echo "ERROR: /var/lib/pacman/db.lck exists. Another pacman is running (or remove stale lock)." >&2
  exit 1
fi

MIN_FREE_GB=10
if [[ "$OMARCHY_SKIP_PACKAGES" == "1" ]]; then
  MIN_FREE_GB=1
fi
FREE_GB=$(df -BG --output=avail / | tail -n1 | tr -dc '0-9')
if [[ -z "$FREE_GB" ]] || (( 10#$FREE_GB < MIN_FREE_GB )); then
  echo "ERROR: Need at least ${MIN_FREE_GB} GiB free on / (found ${FREE_GB:-0} GiB)." >&2
  exit 1
fi

SKIP_LOG="$HOME/omarchy-skipped-pkgs.log"

if [[ "$OMARCHY_SKIP_PACKAGES" == "1" ]]; then
  if ! pacman -Q omarchy >/dev/null 2>&1; then
    echo "ERROR: OMARCHY_SKIP_PACKAGES=1 set, but package 'omarchy' is not installed. Run the full installer first." >&2
    exit 1
  fi
  echo "==> [2/9]–[5/9] Skipped (OMARCHY_SKIP_PACKAGES=1; 'omarchy' is already installed)."
else
  PKGS_DIR="$OFFLINE_SRC_DIR/pkgs"
  CORE_LIST_FILE="$OFFLINE_SRC_DIR/CORE_LIST.txt"
  EXTRA_LIST_FILE="$OFFLINE_SRC_DIR/EXTRA_LIST.txt"
  if [[ ! -d "$PKGS_DIR" ]] || [[ ! -s "$CORE_LIST_FILE" ]]; then
    echo "ERROR: Missing $PKGS_DIR or $CORE_LIST_FILE in $OFFLINE_SRC_DIR." >&2
    exit 1
  fi

  echo "==> [2/9] Building temporary local file:// pacman repository (ZERO Wi-Fi)..."
LOCAL_REPO="/tmp/omarchy-offline-repo"
OFFLINE_PACCONF="/tmp/omarchy-offline-pacman.conf"
sudo rm -rf "$LOCAL_REPO" "$OFFLINE_PACCONF"
mkdir -p "$LOCAL_REPO"

for pkgfile in "$PKGS_DIR"/*.pkg.tar.*; do
  [[ -e "$pkgfile" ]] || continue
  base="${pkgfile##*/}"
  [[ "$base" == *.sig ]] && continue
  ln -sf "$pkgfile" "$LOCAL_REPO/$base"
done

echo "    Indexing packages into local repo (takes ~1-2 min; do not press Ctrl+C)..."
find "$LOCAL_REPO" -maxdepth 1 -name '*.pkg.tar.*' ! -name '*.sig' | sort | xargs -r repo-add "$LOCAL_REPO/omarchy-offline.db.tar.gz"

cat > "$OFFLINE_PACCONF" <<EOF
[options]
HoldPkg     = pacman glibc
Architecture = auto
CheckSpace
SigLevel = Never
LocalFileSigLevel = Never

[omarchy-offline]
SigLevel = Never
Server = file://$LOCAL_REPO
EOF

echo "==> [3/9] Resolving conflicting legacy packages..."
CONFLICT_PKGS=(
  power-profiles-daemon
  ttf-jetbrains-mono-nerd
  nerd-fonts-jetbrains-mono
  asahi-bless
  libva-v4l2_request
  quickshell-git
  hyprland-preview-share-picker-git
  asahi-audio
  asahi-audio-aurora
  alsa-ucm-conf-asahi
  alsa-ucm-conf-asahi-aurora
  jack2
  pulseaudio
  pipewire-jack-client
  pipewire-media-session
  dbus-daemon-units
  iptables-legacy
  arptables
  ebtables
  gstreamer-vaapi
  omarchy-dev
)
for pkg in "${CONFLICT_PKGS[@]}"; do
  if pacman -Q "$pkg" >/dev/null 2>&1; then
    echo "    Removing conflicting package: $pkg"
    sudo pacman -Rdd --noconfirm "$pkg" || true
  fi
done

sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman --config "$OFFLINE_PACCONF" -Sy --noconfirm

echo "==> [4/9] Installing Core 1:1 Omarchy 4.6.1 + Themes + omarchy-mac offline..."
mapfile -t CORE_PKGS < <(grep -Ev '^[[:space:]]*(#|$)' "$CORE_LIST_FILE")
sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman --config "$OFFLINE_PACCONF" -S --needed --noconfirm "${CORE_PKGS[@]}"

: > "$SKIP_LOG"
if [[ -s "$EXTRA_LIST_FILE" ]]; then
  echo "==> [5/9] Installing Extras & Full Base App Suite offline..."
  mapfile -t EXTRA_PKGS < <(grep -Ev '^[[:space:]]*(#|$)' "$EXTRA_LIST_FILE")
  if ! sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman --config "$OFFLINE_PACCONF" -S --needed --noconfirm "${EXTRA_PKGS[@]}"; then
    echo "    Batch extra install hit a partial conflict; installing remaining extras individually..."
    for ep in "${EXTRA_PKGS[@]}"; do
      if ! sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman --config "$OFFLINE_PACCONF" -S --needed --noconfirm "$ep"; then
        echo "failed: $ep" >> "$SKIP_LOG"
      fi
    done
  fi
else
  echo "==> [5/9] No EXTRA_LIST.txt entries to install."
fi
fi

# Configure [omarchy] repo in /etc/pacman.conf (for future online updates) & populate keyring offline
if [[ ! -f /etc/pacman.conf.pre-omarchy-bak ]]; then
  sudo cp -a /etc/pacman.conf /etc/pacman.conf.pre-omarchy-bak
fi
if ! grep -Eq '^[[:space:]]*\[omarchy\]' /etc/pacman.conf; then
  TMP_PACCONF=$(mktemp)
  python3 - /etc/pacman.conf "$TMP_PACCONF" <<'PY'
import sys
from pathlib import Path
src = Path(sys.argv[1]).read_text()
dst = Path(sys.argv[2])
block = (
    "[omarchy]\n"
    "SigLevel = Required DatabaseOptional\n"
    "Server = https://pkgs.omarchy.org/stable/$arch\n\n"
)
if "[core]" in src:
    idx = src.index("[core]")
    dst.write_text(src[:idx] + block + src[idx:])
else:
    dst.write_text(src + "\n" + block)
PY
  sudo tee /etc/pacman.conf >/dev/null < "$TMP_PACCONF"
  rm -f "$TMP_PACCONF"
fi
sudo pacman-key --populate omarchy 2>/dev/null || true

echo "==> [6/9] Cleaning DIY overrides & deploying official Omarchy /etc/skel configs..."
# Reclaim ownership/write bits in case a prior run stopped after sudo cp from /etc/skel
sudo chown -R "$USER:$USER" "$HOME/.config" "$HOME/.local" "$HOME/.bashrc" "$HOME/.bash_profile" 2>/dev/null || true
chmod u+w "$HOME/.bashrc" "$HOME/.bash_profile" 2>/dev/null || true

TS="$(date +%s)"
BAK_DIR="$HOME/.config/pre-real-omarchy.$TS"
mkdir -p "$BAK_DIR"
for entry in hypr waybar wofi alacritty mako gtk-3.0 gtk-4.0 environment.d chromium-flags.conf; do
  if [[ -e "$HOME/.config/$entry" ]]; then
    cp -a "$HOME/.config/$entry" "$BAK_DIR/$entry"
  fi
done
if [[ -e "$HOME/.bashrc" ]]; then
  cp -a "$HOME/.bashrc" "$BAK_DIR/.bashrc"
fi

rm -rf "$HOME/.config/hypr" "$HOME/.config/waybar" "$HOME/.config/wofi" "$HOME/.config/mako"
rm -f "$HOME/.config/environment.d/10-omarchy-path.conf"
rm -f "$HOME/.local/bin/omarchy-launch-browser" \
      "$HOME/.local/bin/omarchy-powermenu" \
      "$HOME/.local/bin/omarchy-install-extras"

if [[ -d /etc/skel/.config ]]; then
  mkdir -p "$HOME/.config"
  sudo cp -a /etc/skel/.config/. "$HOME/.config/"
fi
if [[ -d /etc/skel/.local ]]; then
  mkdir -p "$HOME/.local"
  sudo cp -a /etc/skel/.local/. "$HOME/.local/"
fi
if [[ -f /etc/skel/.bashrc ]]; then
  sudo cp -a /etc/skel/.bashrc "$HOME/.bashrc"
fi
sudo chown -R "$USER:$USER" "$HOME/.config" "$HOME/.local" "$HOME/.bashrc" "$HOME/.bash_profile" 2>/dev/null || true
chmod u+w "$HOME/.bashrc" "$HOME/.bash_profile" 2>/dev/null || true
if ! grep -q "omarchy-local-bin-path" "$HOME/.bashrc" 2>/dev/null; then
  cat >> "$HOME/.bashrc" <<'EOF'

# >>> omarchy-local-bin-path >>>
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
# <<< omarchy-local-bin-path <<<
EOF
fi
if [[ ! -f "$HOME/.bash_profile" ]]; then
  cat > "$HOME/.bash_profile" <<'EOF'
# Source .bashrc if present
[[ -f ~/.bashrc ]] && . ~/.bashrc
EOF
fi
if ! grep -q "omarchy-uwsm-tty" "$HOME/.bash_profile" 2>/dev/null; then
  cat >> "$HOME/.bash_profile" <<'EOF'

# >>> omarchy-uwsm-tty >>>
if [[ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" && "$(tty 2>/dev/null || true)" == "/dev/tty1" ]] && command -v uwsm >/dev/null 2>&1 && uwsm check may-start; then
  exec uwsm start -g -1 -e -D Hyprland hyprland.desktop
fi
# <<< omarchy-uwsm-tty <<<
EOF
fi
sudo chown -R "$USER:$USER" "$HOME/.config" "$HOME/.local" "$HOME/.bashrc" "$HOME/.bash_profile" 2>/dev/null || true

# Aurora manages /boot/efi/limine.conf via aurora-limine-update (no limine-snapper)
rm -f "$HOME/.config/autostart/limine-snapper-notify.desktop"

# Clean old DIY SDDM/X11/NM files replaced by official greetd & omarchy-mac
sudo rm -f /etc/X11/xorg.conf.d/10-apple-drm.conf \
           /etc/sddm.conf.d/10-aurora-hidpi.conf \
           /etc/systemd/system/sddm.service.d/aurora-guard.conf \
           /etc/NetworkManager/conf.d/90-aurora-brcmfmac.conf

# Re-assert safe M5 (J704) s2idle sleep default
sudo mkdir -p /etc/systemd/sleep.conf.d /etc/tmpfiles.d
sudo tee /etc/systemd/sleep.conf.d/10-aurora-sleep.conf >/dev/null <<'EOF'
[Sleep]
AllowSuspend=yes
AllowHibernation=no
MemorySleepMode=
MemorySleepMode=s2idle
EOF
if [[ -r /sys/power/mem_sleep ]] && grep -qw s2idle /sys/power/mem_sleep 2>/dev/null; then
  echo "w /sys/power/mem_sleep - - - - s2idle" | sudo tee /etc/tmpfiles.d/aurora-sleep.conf >/dev/null
fi

validate_wifi_mac() {
  local raw="${1:-}"
  local mac="${raw,,}"
  [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || return 1
  [[ "$mac" != "00:00:00:00:00:00" && "$mac" != "ff:ff:ff:ff:ff:ff" ]] || return 1
  (( (16#${mac:0:2} & 1) == 0 )) || return 1
  printf '%s\n' "$mac"
}

resolve_wifi_mac() {
  local env_val="$1"
  local file1="$2"
  local file2="$3"
  local fallback="$4"
  local label="$5"
  local candidate="" normalized=""

  if [[ -n "$env_val" ]]; then
    candidate="$(printf '%s' "$env_val" | tr -d '[:space:]')"
    if normalized="$(validate_wifi_mac "$candidate")"; then
      printf '%s\n' "$normalized"
      return 0
    fi
    echo "ERROR: Invalid $label MAC from environment: '$candidate'" >&2
    return 1
  fi

  local f
  for f in "$file1" "$file2"; do
    if [[ -r "$f" ]]; then
      candidate="$(tr -d '[:space:]' < "$f" 2>/dev/null || true)"
      if [[ -n "$candidate" ]]; then
        if normalized="$(validate_wifi_mac "$candidate")"; then
          printf '%s\n' "$normalized"
          return 0
        fi
        echo "    WARNING: Ignoring invalid $label MAC in $f: '$candidate'" >&2
      fi
    fi
  done

  printf '%s\n' "${fallback,,}"
}

TARGET_WIFI_MAC="$(resolve_wifi_mac "${OMARCHY_WIFI_MAC:-}" "$OFFLINE_SRC_DIR/wifi-mac.txt" "/mnt/off/wifi-mac.txt" "" "target Wi-Fi")"
HW_WIFI_MAC="$(resolve_wifi_mac "${OMARCHY_WIFI_MAC_HW:-}" "$OFFLINE_SRC_DIR/wifi-mac-hw.txt" "/mnt/off/wifi-mac-hw.txt" "" "hardware Wi-Fi")"

if [[ -n "$TARGET_WIFI_MAC" ]]; then
  echo "==> [7/9] Configuring Wi-Fi MAC cloning ($TARGET_WIFI_MAC; hw ${HW_WIFI_MAC:-unset}) across udev/iwd/NM..."
else
  echo "==> [7/9] Configuring Wi-Fi defaults (no target MAC provided; skipping 10-aurora-wifi-mac.link override)..."
fi
sudo mkdir -p /etc/systemd/network /etc/iwd /etc/NetworkManager/conf.d /usr/local/sbin /etc/systemd/system/omarchy-wifi-resume-fix.service.d

if [[ -n "$HW_WIFI_MAC" ]]; then
  printf '%s\n' "$HW_WIFI_MAC" | sudo tee /etc/aurora-wifi-mac-hw >/dev/null
  sudo chmod 0644 /etc/aurora-wifi-mac-hw
fi

if [[ -n "$TARGET_WIFI_MAC" ]]; then
  printf '%s\n' "$TARGET_WIFI_MAC" | sudo tee /etc/aurora-wifi-mac >/dev/null
  sudo chmod 0644 /etc/aurora-wifi-mac

  sudo tee /etc/systemd/network/10-aurora-wifi-mac.link >/dev/null <<EOF
# Matches this MacBook Pro M5 Broadcom Wi-Fi adapter (brcmfmac)
# and applies the target Wi-Fi MAC address at udev/link level (survives reboot & resume reload).
# Includes NamePolicy=keep kernel so 80-iwd.link's naming policy is preserved.
[Match]
Driver=brcmfmac
Type=wlan

[Link]
NamePolicy=keep kernel
MACAddress=$TARGET_WIFI_MAC
EOF
fi

sudo tee /usr/local/sbin/aurora-apply-wifi-mac >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

raw="${1:-}"
from_arg=1
if [[ -z "$raw" ]]; then
  from_arg=0
  if [[ -r /etc/aurora-wifi-mac ]]; then
    raw="$(tr -d '[:space:]' < /etc/aurora-wifi-mac 2>/dev/null || true)"
  fi
fi
if [[ -z "$raw" && "$from_arg" -eq 0 ]]; then
  exit 0
fi
target="${raw,,}"
if [[ ! "$target" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || \
   [[ "$target" == "00:00:00:00:00:00" || "$target" == "ff:ff:ff:ff:ff:ff" ]] || \
   (( (16#${target:0:2} & 1) != 0 )); then
  echo "aurora-apply-wifi-mac: invalid or missing target MAC: '${raw:-<empty>}'" >&2
  exit 1
fi

for n in /sys/class/net/*; do
  [[ -e "$n/device/driver" ]] || continue
  drv="$(readlink -f "$n/device/driver" 2>/dev/null || true)"
  [[ "$drv" == */brcmfmac ]] || continue
  iface="${n##*/}"
  cur=""
  if [[ -r "$n/address" ]]; then
    cur="$(tr 'A-F' 'a-f' < "$n/address" | tr -d '[:space:]')"
  fi
  if [[ "$cur" == "$target" ]]; then
    continue
  fi
  ip link set dev "$iface" down 2>/dev/null || true
  ip link set dev "$iface" address "$target" || true
  ip link set dev "$iface" up 2>/dev/null || true
done
EOF
sudo chmod 0755 /usr/local/sbin/aurora-apply-wifi-mac

# Note: do NOT add an iwd.service.d ExecStartPre because iwd.service sets LimitNPROC=1.
sudo tee /etc/systemd/system/aurora-wifi-mac.service >/dev/null <<'EOF'
[Unit]
Description=Apply target Wi-Fi MAC address to brcmfmac
After=systemd-udev-settle.service
Before=iwd.service NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/aurora-apply-wifi-mac

[Install]
WantedBy=multi-user.target
EOF

sudo tee /etc/systemd/system/omarchy-wifi-resume-fix.service.d/10-aurora-wifi-mac.conf >/dev/null <<'EOF'
[Service]
ExecStartPost=-/usr/local/sbin/aurora-apply-wifi-mac
EOF

sudo tee /etc/iwd/main.conf >/dev/null <<'EOF'
# Replaces /usr/lib/omarchy-mac/iwd/main.conf; preserves BCM4388 6 GHz disable,
# keeps the systemd .link MAC, and prevents iwd from recreating wlan0 (resetting MAC).
[General]
AddressRandomization=disabled

[DriverQuirks]
DefaultInterface=brcmfmac

[Rank]
BandModifier6GHz=0.0
EOF

sudo tee /etc/NetworkManager/conf.d/30-aurora-wifi-mac.conf >/dev/null <<'EOF'
# Keep the systemd .link MAC across scans and connections (with wifi.backend=iwd).
[device-aurora-wifi-mac]
wifi.scan-rand-mac-address=no

[connection-aurora-wifi-mac]
wifi.cloned-mac-address=preserve
EOF

if command -v nmcli >/dev/null 2>&1; then
  while IFS=: read -r uuid type; do
    [[ "$type" == "802-11-wireless" ]] || continue
    ssid=$(nmcli -g 802-11-wireless.ssid connection show uuid "$uuid" 2>/dev/null || true)
    echo "    Setting cloned-mac-address=preserve on NM Wi-Fi profile: ${ssid:-unnamed} ($uuid)"
    sudo nmcli connection modify "$uuid" \
      802-11-wireless.cloned-mac-address preserve \
      802-11-wireless.mac-address-randomization never || true
  done < <(nmcli --terse --fields UUID,TYPE connection show 2>/dev/null || true)
fi

if sudo sh -c 'grep -RqlE "^[[:space:]]*(AddressOverride|AlwaysRandomizeAddress)[[:space:]]*=" /var/lib/iwd/*.psk 2>/dev/null'; then
  echo "    WARNING: Found AddressOverride/AlwaysRandomizeAddress in /var/lib/iwd/*.psk (ignored while AddressRandomization=disabled)."
fi

mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/check-wifi-mac" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cfg="$(tr -d '[:space:]' < /etc/aurora-wifi-mac 2>/dev/null || echo 'unset')"
hw="$(tr -d '[:space:]' < /etc/aurora-wifi-mac-hw 2>/dev/null || echo 'unset')"
found=0
for n in /sys/class/net/*; do
  [[ -e "$n/device/driver" ]] || continue
  drv="$(readlink -f "$n/device/driver" 2>/dev/null || true)"
  [[ "$drv" == */brcmfmac ]] || continue
  iface="${n##*/}"
  cur="$(tr 'A-F' 'a-f' < "$n/address" 2>/dev/null | tr -d '[:space:]')"
  echo "interface : $iface (brcmfmac)"
  echo "current   : ${cur:-unknown}"
  found=1
done
if [[ "$found" -eq 0 ]]; then
  echo "interface : none (no brcmfmac device found)"
  ip -brief link show 2>/dev/null || true
fi
echo "configured: $cfg"
echo "hardware  : $hw"
EOF

cat > "$HOME/.local/bin/set-omarchy-mac" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: set-omarchy-mac <mac|hw|status> [--force]" >&2
  exit 1
}

validate_mac() {
  local raw="${1:-}"
  local mac="${raw,,}"
  [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || return 1
  [[ "$mac" != "00:00:00:00:00:00" && "$mac" != "ff:ff:ff:ff:ff:ff" ]] || return 1
  (( (16#${mac:0:2} & 1) == 0 )) || return 1
  printf '%s\n' "$mac"
}

show_status() {
  local cfg hw found=0
  cfg="$(tr -d '[:space:]' < /etc/aurora-wifi-mac 2>/dev/null || echo 'unset')"
  hw="$(tr -d '[:space:]' < /etc/aurora-wifi-mac-hw 2>/dev/null || echo 'unset')"
  for n in /sys/class/net/*; do
    [[ -e "$n/device/driver" ]] || continue
    drv="$(readlink -f "$n/device/driver" 2>/dev/null || true)"
    [[ "$drv" == */brcmfmac ]] || continue
    iface="${n##*/}"
    cur="$(tr 'A-F' 'a-f' < "$n/address" 2>/dev/null | tr -d '[:space:]')"
    echo "$iface (brcmfmac): current=${cur:-unknown} configured=$cfg hardware=$hw"
    found=1
  done
  if [[ "$found" -eq 0 ]]; then
    echo "no brcmfmac interface found (configured=$cfg hardware=$hw)"
  fi
}

ARG=""
FORCE=0
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    -h|--help) usage ;;
    *)
      if [[ -n "$ARG" ]]; then
        usage
      fi
      ARG="$a"
      ;;
  esac
done

if [[ -z "$ARG" || "$ARG" == "status" ]]; then
  show_status
  exit 0
fi

case "$ARG" in
  hw)
    raw="$(tr -d '[:space:]' < /etc/aurora-wifi-mac-hw 2>/dev/null || true)"
    if [[ -z "$raw" ]]; then
      echo "ERROR: /etc/aurora-wifi-mac-hw is not set. Pass the MAC address explicitly." >&2
      exit 1
    fi
    ;;
  *)
    raw="$ARG"
    ;;
esac

if ! target="$(validate_mac "$raw")"; then
  echo "ERROR: Invalid unicast MAC address: '$raw'" >&2
  exit 1
fi

printf '%s\n' "$target" | sudo tee /etc/aurora-wifi-mac >/dev/null
sudo chmod 0644 /etc/aurora-wifi-mac
sudo tee /etc/systemd/network/10-aurora-wifi-mac.link >/dev/null <<LINK_EOF
# Matches this MacBook Pro M5 Broadcom Wi-Fi adapter (brcmfmac)
# and applies the target Wi-Fi MAC address at udev/link level (survives reboot & resume reload).
# Includes NamePolicy=keep kernel so 80-iwd.link's naming policy is preserved.
[Match]
Driver=brcmfmac
Type=wlan

[Link]
NamePolicy=keep kernel
MACAddress=$target
LINK_EOF

sudo udevadm control --reload 2>/dev/null || true
sudo systemctl enable aurora-wifi-mac.service >/dev/null 2>&1 || true

if [[ -n "${SSH_CONNECTION:-}" && "$FORCE" -ne 1 ]]; then
  echo "Updated configured MAC to $target."
  echo "WARNING: SSH session detected; skipping live Wi-Fi bounce. Reboot or re-run with --force to apply now."
  exit 0
fi

if [[ -x /usr/local/sbin/aurora-apply-wifi-mac ]]; then
  iwd_was_active=0
  if systemctl is-active --quiet iwd.service 2>/dev/null; then
    iwd_was_active=1
    sudo systemctl stop iwd.service || true
  fi
  sudo /usr/local/sbin/aurora-apply-wifi-mac "$target"
  if [[ "$iwd_was_active" -eq 1 ]]; then
    sudo systemctl start iwd.service || true
  fi
fi

show_status
EOF

cat > "$HOME/.local/bin/start-omarchy" <<'EOF'
#!/usr/bin/env bash
exec uwsm start -g -1 -e -D Hyprland hyprland.desktop
EOF
chmod +x "$HOME/.local/bin/check-wifi-mac" "$HOME/.local/bin/set-omarchy-mac" "$HOME/.local/bin/start-omarchy"

echo "==> [8/9] Running official Omarchy 4.6.1 & omarchy-mac provisioning offline..."
export OMARCHY_PATH="/usr/share/omarchy"
export OMARCHY_INSTALL="$OMARCHY_PATH/install"
export OMARCHY_SETUP_CONTEXT="runtime"
export OMARCHY_MAC_SETUP_OFFLINE="1"
export PATH="$OMARCHY_PATH/bin:/usr/bin:$HOME/.local/bin:$PATH"
if [[ -r /etc/profile.d/omarchy.sh ]]; then
  set +u
  # shellcheck disable=SC1091
  . /etc/profile.d/omarchy.sh || true
  set -u
fi

for cfg_script in \
  theme-system.sh \
  browser-policy.sh \
  increase-lockout-limit.sh \
  ssh-command-path.sh \
  ssh-keepalive.sh \
  ntsync.sh \
  firewall.sh; do
  if [[ -f "$OMARCHY_INSTALL/config/$cfg_script" ]]; then
    echo "    Running config/$cfg_script..."
    sudo env OMARCHY_PATH="$OMARCHY_PATH" OMARCHY_INSTALL="$OMARCHY_INSTALL" OMARCHY_SETUP_CONTEXT=runtime \
      bash "$OMARCHY_INSTALL/config/$cfg_script" || echo "    WARNING: $cfg_script reported non-zero status (continuing)."
  fi
done

sudo chown -R "$USER:$USER" "$HOME/.config" "$HOME/.local" 2>/dev/null || true
chmod u+w "$HOME/.config/xdg-terminals.list" 2>/dev/null || true
cat > "$HOME/.config/xdg-terminals.list" <<'EOF'
# Terminal emulator preference order for xdg-terminal-exec
com.mitchellh.ghostty.desktop
foot.desktop
EOF

/usr/bin/omarchy-provision-user --first-install || true

mkdir -p "$HOME/.config/omarchy/themes" "$HOME/.config/btop/themes"
DEFAULT_THEME=$(/usr/bin/omarchy-theme-default 2>/dev/null || echo "tokyo-night")
DEFAULT_THEME="${DEFAULT_THEME:-tokyo-night}"
if [[ ! -s "$HOME/.local/state/omarchy/current/theme.name" ]]; then
  OMARCHY_THEME_HEADLESS=1 /usr/bin/omarchy-theme-set "$DEFAULT_THEME" || true
fi
/usr/bin/omarchy-theme-set-qt 2>/dev/null || true
/usr/bin/omarchy-theme-set-splash 2>/dev/null || true
if [[ -e "$HOME/.local/state/omarchy/current/theme/btop.theme" ]]; then
  ln -snf "$HOME/.local/state/omarchy/current/theme/btop.theme" "$HOME/.config/btop/themes/current.theme" || true
fi

sudo env OMARCHY_PATH="$OMARCHY_PATH" /usr/bin/omarchy-apply-lock || echo "    WARNING: omarchy-apply-lock failed (continuing)"
if [[ ! -f /etc/pam.d/omarchy-lock-password ]]; then
  echo "    Creating failsafe /etc/pam.d/omarchy-lock-password..."
  sudo tee /etc/pam.d/omarchy-lock-password >/dev/null <<'EOF'
#%PAM-1.0
auth       required                    pam_faillock.so preauth silent deny=10 unlock_time=120
-auth      [success=2 default=ignore]  pam_systemd_home.so
auth       [success=1 default=bad]     pam_unix.so try_first_pass nullok
auth       [default=die]               pam_faillock.so authfail deny=10 unlock_time=120
auth       optional                    pam_permit.so
auth       required                    pam_env.so
auth       required                    pam_faillock.so authsucc
account    include                     system-local-login
EOF
fi
sudo env OMARCHY_MAC_SETUP_OFFLINE=1 /usr/bin/omarchy-mac-setup-system || echo "    WARNING: omarchy-mac-setup-system reported non-zero (continuing)"
sudo chown -R "$USER:$USER" "$HOME/.config" "$HOME/.local" 2>/dev/null || true
/usr/bin/omarchy-mac-setup-user || echo "    WARNING: omarchy-mac-setup-user reported non-zero (continuing)"
if command -v omarchy-theme-set-vscode >/dev/null 2>&1; then
  /usr/bin/omarchy-theme-set-vscode 2>/dev/null || true
fi

rm -f "$HOME/.local/state/omarchy/done/first-run-user" 2>/dev/null || sudo rm -f "$HOME/.local/state/omarchy/done/first-run-user" || true

# Safe Omarchy Plymouth boot splash (preserves 100% of Aurora M5 hooks; never calls omarchy-refresh-limine/omarchy-boot-rebuild)
if [[ -d /usr/share/plymouth/themes/omarchy ]]; then
  if ! grep -Eq '^[[:space:]]*Theme=omarchy([[:space:]]|$)' /etc/plymouth/plymouthd.conf 2>/dev/null; then
    if [[ -f /usr/share/omarchy/etc-overrides/plymouth-plymouthd.conf ]]; then
      echo "    Configuring /etc/plymouth/plymouthd.conf (Theme=omarchy)..."
      sudo mkdir -p /etc/plymouth
      sudo cp -f /usr/share/omarchy/etc-overrides/plymouth-plymouthd.conf /etc/plymouth/plymouthd.conf
    fi
  fi
fi

if command -v plymouth >/dev/null 2>&1 && [[ -f /usr/lib/initcpio/install/plymouth && -d /usr/share/plymouth/themes/omarchy ]]; then
  PLYMOUTH_CONF="/etc/mkinitcpio.conf.d/99-aurora-plymouth.conf"
  TMP_PLYMOUTH_CONF="$(mktemp)"
  cat > "$TMP_PLYMOUTH_CONF" <<'EOF'
# Insert plymouth right after systemd while preserving 100% of Aurora M5 hooks.
if [[ -f /usr/lib/initcpio/install/plymouth ]] &&
   [[ " ${HOOKS[*]:-} " == *" systemd "* ]] &&
   [[ " ${HOOKS[*]:-} " != *" plymouth "* ]]; then
  _aurora_new_hooks=()
  for _h in "${HOOKS[@]}"; do
    _aurora_new_hooks+=("$_h")
    [[ "$_h" == "systemd" ]] && _aurora_new_hooks+=(plymouth)
  done
  HOOKS=("${_aurora_new_hooks[@]}")
  unset _aurora_new_hooks _h
fi
EOF
  PLYMOUTH_HOOK_CHANGED=0
  if [[ ! -f "$PLYMOUTH_CONF" ]] || ! cmp -s "$TMP_PLYMOUTH_CONF" "$PLYMOUTH_CONF"; then
    echo "    Writing $PLYMOUTH_CONF (preserving all Aurora M5 hooks)..."
    sudo mkdir -p /etc/mkinitcpio.conf.d
    sudo tee "$PLYMOUTH_CONF" >/dev/null < "$TMP_PLYMOUTH_CONF"
    sudo chmod 0644 "$PLYMOUTH_CONF"
    PLYMOUTH_HOOK_CHANGED=1
  fi
  rm -f "$TMP_PLYMOUTH_CONF"

  NEED_INITRAMFS_REBUILD="$PLYMOUTH_HOOK_CHANGED"
  if [[ "$NEED_INITRAMFS_REBUILD" -eq 0 && -f /boot/initramfs-linux-aurora.img ]] && command -v lsinitcpio >/dev/null 2>&1; then
    if ! lsinitcpio /boot/initramfs-linux-aurora.img 2>/dev/null | grep 'plymouth' >/dev/null; then
      NEED_INITRAMFS_REBUILD=1
    fi
  fi

  if [[ "$NEED_INITRAMFS_REBUILD" -eq 1 && -f /etc/mkinitcpio.d/linux-aurora.preset ]]; then
    if [[ -f /boot/initramfs-linux-aurora.img && ! -f /boot/initramfs-linux-aurora.img.pre-plymouth ]]; then
      echo "    Backing up /boot/initramfs-linux-aurora.img -> /boot/initramfs-linux-aurora.img.pre-plymouth..."
      sudo cp -a /boot/initramfs-linux-aurora.img /boot/initramfs-linux-aurora.img.pre-plymouth
    fi
    echo "    Rebuilding initramfs for linux-aurora with Plymouth splash..."
    if ! sudo mkinitcpio -p linux-aurora; then
      echo "    WARNING: mkinitcpio -p linux-aurora failed; reverting $PLYMOUTH_CONF and restoring backup initramfs."
      sudo rm -f "$PLYMOUTH_CONF"
      if [[ -f /boot/initramfs-linux-aurora.img.pre-plymouth ]]; then
        sudo cp -a /boot/initramfs-linux-aurora.img.pre-plymouth /boot/initramfs-linux-aurora.img
      fi
    fi
  fi
else
  echo "    Skipping Plymouth initramfs hook (plymouth binary/hook or omarchy theme not present)."
fi

# Safe Limine branding & splash cmdline (runs AFTER mkinitcpio -p linux-aurora because 95-aurora-limine rewrites limine.conf)
if sudo test -f /boot/efi/limine.conf; then
  if ! sudo test -f /boot/efi/limine.conf.pre-omarchy; then
    echo "    Backing up /boot/efi/limine.conf -> /boot/efi/limine.conf.pre-omarchy..."
    sudo cp -f /boot/efi/limine.conf /boot/efi/limine.conf.pre-omarchy
  fi
  TMP_LIMINE="$(sudo mktemp)"
  if sudo python3 - /boot/efi/limine.conf "$TMP_LIMINE" <<'PY'
import re
import sys
from pathlib import Path

src_path = Path(sys.argv[1])
dst_path = Path(sys.argv[2])
orig = src_path.read_text()
lines = orig.splitlines(keepends=True)

visual_keys = [
    ("interface_branding", "Omarchy"),
    ("interface_branding_color", "9ece6a"),
    ("interface_help_color", "9ece6a"),
    ("interface_help_color_bright", "9ece6a"),
    ("term_background", "1a1b26"),
    ("backdrop", "1a1b26"),
    ("term_foreground", "c0caf5"),
    ("term_foreground_bright", "c0caf5"),
    ("term_background_bright", "24283b"),
    ("term_palette", "15161e;f7768e;9ece6a;e0af68;7aa2f7;bb9af7;7dcfff;a9b1d6"),
    ("term_palette_bright", "414868;f7768e;9ece6a;e0af68;7aa2f7;bb9af7;7dcfff;c0caf5"),
]

first_entry_idx = next((i for i, l in enumerate(lines) if l.lstrip().startswith("/")), len(lines))
global_lines = lines[:first_entry_idx]
entry_lines = lines[first_entry_idx:]

existing_keys = set()
key_re = re.compile(r"^\s*([A-Za-z0-9_]+)\s*:")
for l in global_lines:
    s = l.lstrip()
    if not s or s.startswith("#"):
        continue
    m = key_re.match(l)
    if m:
        existing_keys.add(m.group(1).lower())

additions = [f"{k}: {v}\n" for k, v in visual_keys if k.lower() not in existing_keys]
if additions:
    if global_lines and global_lines[-1].strip() != "":
        additions.append("\n")
    global_lines = global_lines + additions

# Split entries and append missing quiet/splash/systemd.tty.term.console=dumb ONLY on linux-aurora cmdline lines
entries = []
cur = []
for l in entry_lines:
    if l.lstrip().startswith("/") and cur:
        entries.append(cur)
        cur = [l]
    else:
        cur.append(l)
if cur:
    entries.append(cur)

cmdline_re = re.compile(r"^(\s*(?:kernel_)?cmdline\s*:\s*)(.*?)(\r?\n?)$")
required_tokens = ("quiet", "splash", "systemd.tty.term.console=dumb")

new_entry_lines = []
for ent in entries:
    is_aurora = any("linux-aurora" in l for l in ent)
    if not is_aurora:
        new_entry_lines.extend(ent)
        continue
    for l in ent:
        m = cmdline_re.match(l)
        if m:
            prefix, val, nl = m.groups()
            tokens = val.split()
            updated = val.rstrip()
            for tok in required_tokens:
                if tok not in tokens:
                    updated = f"{updated} {tok}" if updated else tok
                    tokens.append(tok)
            new_entry_lines.append(f"{prefix}{updated}{nl or chr(10)}")
        else:
            new_entry_lines.append(l)

out = "".join(global_lines + new_entry_lines)
dst_path.write_text(out)
PY
  then
    if ! sudo cmp -s "$TMP_LIMINE" /boot/efi/limine.conf; then
      echo "    Applying safe Omarchy branding & splash cmdline to /boot/efi/limine.conf..."
      sudo cp -f "$TMP_LIMINE" /boot/efi/limine.conf
    else
      echo "    /boot/efi/limine.conf already has Omarchy branding & splash cmdline."
    fi
    echo "    Note: aurora-limine-update overwrites /boot/efi/limine.conf on kernel updates; re-run finish.sh if you want branding/splash re-applied."
  else
    echo "    WARNING: Failed to update /boot/efi/limine.conf (backup intact at /boot/efi/limine.conf.pre-omarchy)."
  fi
  sudo rm -f "$TMP_LIMINE"
fi

echo "==> [9/9] Enabling greetd Omarchy login & official services..."
for dm in sddm.service gdm.service lightdm.service ly.service; do
  sudo systemctl disable "$dm" 2>/dev/null || true
done
sudo systemctl set-default graphical.target
sudo systemctl daemon-reload 2>/dev/null || true
sudo systemd-sysusers 2>/dev/null || true
sudo udevadm control --reload 2>/dev/null || true
sudo systemctl enable aurora-wifi-mac.service >/dev/null 2>&1 || true

for svc in \
  cups.socket \
  cups.path \
  avahi-daemon.service \
  linux-modules-cleanup.service \
  docker.socket \
  systemd-resolved.service \
  NetworkManager.service \
  power-profiles-daemon.service \
  systemd-oomd.service \
  omarchy-shutdown-ramfs.timer \
  seatd.service \
  iwd.service \
  bluetooth.service \
  ufw.service; do
  if systemctl list-unit-files --no-legend --no-pager "$svc" 2>/dev/null | grep -q "^${svc}"; then
    sudo systemctl enable "$svc" || true
  fi
done
if [[ -n "$TARGET_WIFI_MAC" ]]; then
  sudo systemctl enable aurora-wifi-mac.service || true
fi
sudo systemctl mask NetworkManager-wait-online.service 2>/dev/null || true

if ! sudo /usr/bin/omarchy-system-login "$USER"; then
  echo "    WARNING: /usr/bin/omarchy-system-login failed; falling back to tuigreet."
  sudo systemd-tmpfiles --create tuigreet.conf 2>/dev/null || true
  sudo mkdir -p /etc/greetd
  sudo tee /etc/greetd/config.toml >/dev/null <<'EOF'
[terminal]
vt = 1

[default_session]
command = "tuigreet --time --asterisks --remember --remember-session --cmd 'uwsm start -g -1 -e -D Hyprland hyprland.desktop'"
user = "greeter"
EOF
fi
sudo systemctl enable --force greetd.service

echo ""
echo "=== Verification Summary ==="
grep -E 'greeter|login-session|uwsm' /etc/greetd/config.toml || true
ls -l /etc/pam.d/omarchy-lock-password "$HOME/.config/hypr/hyprland.lua" /etc/systemd/network/10-aurora-wifi-mac.link 2>/dev/null || true
grep -E 'Driver|MACAddress' /etc/systemd/network/10-aurora-wifi-mac.link 2>/dev/null || true
echo "aurora-mac : $(systemctl is-enabled aurora-wifi-mac.service 2>/dev/null || echo unknown)"
echo "plymouth   : $(test -f /etc/mkinitcpio.conf.d/99-aurora-plymouth.conf && echo enabled || echo skipped)"
echo "limine bak : $(sudo test -f /boot/efi/limine.conf.pre-omarchy && echo /boot/efi/limine.conf.pre-omarchy || echo none)"
if [[ -s "$SKIP_LOG" ]]; then
  echo "Skipped    : $(wc -l < "$SKIP_LOG") optional pkg(s) (see $SKIP_LOG)"
fi
echo "uwsm       : $(command -v uwsm || echo missing)"
echo "default tgt: $(systemctl get-default 2>/dev/null || echo unknown)"
echo "Theme      : $(cat "$HOME/.local/state/omarchy/current/theme.name" 2>/dev/null || echo "$DEFAULT_THEME")"
echo "greetd     : $(systemctl is-enabled greetd.service 2>/dev/null || echo unknown)"
echo "iwd        : $(systemctl is-enabled iwd.service 2>/dev/null || echo unknown)"
echo "ufw        : $(systemctl is-enabled ufw.service 2>/dev/null || echo unknown)"
IWD_PSK_COUNT=$(sudo sh -c 'ls -1 /var/lib/iwd/*.psk 2>/dev/null | wc -l' || echo 0)
echo "iwd PSKs   : ${IWD_PSK_COUNT} saved Wi-Fi profile(s)"
echo ""
echo "=================================================================="
echo " OFFLINE 1:1 Official Omarchy 4.6.1 + Wi-Fi MAC & Branding Ready!"
echo "   Target Wi-Fi MAC           : ${TARGET_WIFI_MAC:-not configured (hardware default)} (on brcmfmac; hw ${HW_WIFI_MAC:-unset})"
echo "   Backup of previous configs : $BAK_DIR"
echo "   Upgrade log                : $HOME/omarchy-offline-upgrade.log"
echo "   Check / switch Wi-Fi MAC   : check-wifi-mac | set-omarchy-mac <mac|hw|status>"
echo "   Reboot now                 : sudo reboot"
echo "=================================================================="
