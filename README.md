# Omarchy M5 Offline Installer

> [!NOTE]
> **AI-Generated Notice:** The scripts, tooling, and documentation in this repository were AI-generated. Review every script (especially `diskutil`, `sudo`, and bootloader/partition steps) before running it, and keep backups of your system and data.

100% offline **Omarchy 4.6.1** installer, transfer-partition scripts, Wi-Fi MAC helper, and diagnostic log collector for **MacBook Pro M5 (J704)** running **Aurora Arch Linux ARM**.

The installer builds a strict `vercmp` + soname-verified offline package bundle on macOS, packs it onto a temporary FAT32 transfer partition (`OMARCHYOFF`), and deploys official Omarchy 4.6.1 without touching `linux-aurora`, `mesa-aurora`, `vulkan-aurora`, or Aurora's bootloader/firmware partitions.

## MacBook Pro M5 (J704) Status

| Subsystem | Status | Notes |
| --- | --- | --- |
| Kernel / Boot | Working | Preserves `linux-aurora`, `aurora-boot`, `uboot-aurora`, and Limine. |
| GPU / Display | Working | Keeps `mesa-aurora`, `vulkan-aurora`, and `aurora-flatpak-gl` untouched. |
| Wi-Fi (BCM4388) | Working | Disables 6 GHz via `BandModifier6GHz=0.0` in `/etc/iwd/main.conf` for stability. Optional MAC cloning included. |
| Sleep | Working | Forces `s2idle` via `/etc/systemd/sleep.conf.d/10-aurora-sleep.conf`. |
| Internal Speakers | Limited / Unsupported | Upstream M5 (J704) speaker DSP calibration is incomplete; use headphones or Bluetooth audio. `asahi-audio` conflicts are stripped automatically in favor of `aurora-audio`. |
| Touch ID | Unsupported | No Linux Touch ID integration; unlock with your password (`pam_faillock` + `pam_unix`). |

## Repository Layout

```text
.
├── Install-Omarchy-M5.command         # macOS interactive/CLI launcher
├── scripts/
│   ├── build-offline-full.py          # Strict vercmp + soname bundle builder (macOS/Linux)
│   ├── make-transfer-partition.sh     # Creates/reuses ~6.6 GB FAT32 OMARCHYOFF & packs pax .tar
│   ├── remove-transfer-partition.sh   # Deletes OMARCHYOFF and reclaims macOS APFS space
│   ├── install-offline.sh             # Linux 9-stage offline Omarchy installer ([1/9]-[9/9])
│   ├── brand-boot-picker.sh           # Optional macOS Startup Manager volume rename/icon tool
│   └── g.sh                           # Secret-free Linux diagnostic log collector
├── manifests/
│   ├── CORE_LIST.txt                  # Explicit core package targets
│   ├── EXTRA_LIST.txt                 # Explicit extra/app package targets
│   └── manifest.txt                   # Full resolved package list + SHA-256 checksums
├── LICENSE
└── README.md
```

## Prerequisites

- **macOS host** with at least **26 GB** free APFS headroom (the script shrinks `disk0s2` by 6 GiB and enforces a 20 GB safety floor).
- **Internet access once on macOS** to download the offline package bundle via `scripts/build-offline-full.py` (no Wi-Fi required in Linux).
- **Python 3** and **`bsdtar`** (bundled on macOS).
- **Linux target** running Aurora Arch Linux ARM with at least **13 GiB** free on `/var/tmp` (for extracting the offline archive) and **10 GiB** free on `/`.

## Step 1 — Install the Aurora Base

If you are starting from a fresh disk or wiped the Linux partitions, run `Aurora-Installer-0.2.0.dmg` from macOS first to create the Apple-blessed Aurora Arch Linux ARM base and complete its initial setup.

## Step 2 — Build the Offline Bundle

Run the bundle builder on macOS. It resolves every dependency strictly against `aurora`, `omarchy`, `core`, `extra`, and `alarm` (excluding 37 protected Aurora hardware packages), checks for conflicts, and SHA-256 verifies every downloaded archive.

```bash
python3 scripts/build-offline-full.py
```

Optional environment variables:

- `REPO_DBS_DIR` — cache directory for `.db` sync files (default: `./work/repo-dbs`).
- `OUT_DIR` — destination bundle directory (default: `~/Downloads/Omarchy-Offline-Full`).
- `OLD_CACHE` — optional existing package cache directory to reuse matching SHA-256 files.
- `WIFI_EFI_DIR` — optional directory to stage tiny offline `iwd`/`ell`/`omarchy-keyring` packages.

## Step 3 — Prepare the `OMARCHYOFF` Transfer Partition

Use the launcher (double-click in Finder or run in Terminal):

```bash
bash ./Install-Omarchy-M5.command --prepare
```

Or pass a custom bundle path:

```bash
BUNDLE_DIR=/path/to/Omarchy-Offline-Full bash ./Install-Omarchy-M5.command --prepare
```

Other launcher flags:

```bash
bash ./Install-Omarchy-M5.command --status            # Read-only status (disk0, bundle, MAC, logs)
bash ./Install-Omarchy-M5.command --prepare --repack  # Force repacking omarchy-offline.tar
bash ./Install-Omarchy-M5.command --finish            # Refresh scripts & MAC files only (no sudo)
bash ./Install-Omarchy-M5.command --mac 02:11:22:33:44:55
bash ./Install-Omarchy-M5.command --brand             # Optional: brand Startup Manager as Omarchy
bash ./Install-Omarchy-M5.command --unbrand           # Revert Startup Manager to Aurora Alarm
bash ./Install-Omarchy-M5.command --cleanup           # Delete OMARCHYOFF and reclaim APFS space
```

> **Why an uncompressed `.tar` on FAT32?**  
> Arch Linux packages with epochs contain `:` in their filenames (for example `1:2.3.4-1`), which FAT32 forbids. `make-transfer-partition.sh` packs the bundle into a single uncompressed **pax** archive (`omarchy-offline.tar`) with `--no-xattrs --no-mac-metadata` and a SHA-256 checksum, preserving `:` filenames cleanly inside the 4 GiB FAT32 file-size limit.

## Step 4 — Install Offline in Linux

Reboot into Aurora Arch Linux ARM, log in as your regular user (do **not** run as root — `run.sh` prompts for `sudo` once), and run:

```bash
sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/run.sh
```

Wait for `[1/9]`–`[9/9]` to complete, then reboot:

```bash
sudo reboot
```

### Fast Finish-Only Mode (`[6/9]`–`[9/9]`)

If packages are already installed and you only need to re-apply configs, Wi-Fi MAC settings, Plymouth, Limine branding, or `greetd` (for example after a `linux-aurora` kernel update overwrites `/boot/efi/limine.conf`), run:

```bash
sudo mkdir -p /mnt/off && sudo mount -L OMARCHYOFF /mnt/off && bash /mnt/off/finish.sh
sudo reboot
```

## Step 5 — Cleanup the Temporary Partition

Once Omarchy boots cleanly, reboot back into macOS, remove the temporary ~6.6 GB `OMARCHYOFF` partition, and expand macOS APFS (`disk0s2`) back to full size:

```bash
bash ./Install-Omarchy-M5.command --cleanup
# or directly:
bash ./scripts/remove-transfer-partition.sh
```

The cleanup script strictly refuses to touch `disk0s1`, `disk0s2`, or any APFS, EFI, or Linux partition.

## Optional — Startup Manager Boot-Picker Branding

To rename the unsealed Aurora Alarm APFS System stub volume (inside a `<= 10 GB` container) to `Omarchy` and apply the Omarchy icon:

```bash
bash ./scripts/brand-boot-picker.sh
```

- Auto-detects the single matching unsealed `System` volume named `Aurora Alarm` or `Omarchy`. If multiple candidates exist, pass `--uuid <UUID>`.
- Auto-downloads the official `icon.png` from `omacom/omarchy` and builds a temporary `.icns` unless `--icon <path>` (`.icns` or `.png`) is supplied.
- Backs up the original `.VolumeIcon.icns` to `~/Downloads/aurora-original-VolumeIcon.icns`.

Revert at any time:

```bash
bash ./scripts/brand-boot-picker.sh --revert
```

## Wi-Fi MAC Cloning & Helpers

On networks that bind access to your macOS Wi-Fi MAC (such as captive portals or MAC-filtered routers), `Install-Omarchy-M5.command` auto-detects your active `en0` MAC and hardware MAC on macOS and writes `wifi-mac.txt` / `wifi-mac-hw.txt` to `OMARCHYOFF`.

- If neither `OMARCHY_WIFI_MAC` nor `wifi-mac.txt` is present, `install-offline.sh` cleanly skips writing `/etc/systemd/network/10-aurora-wifi-mac.link` and leaves your hardware MAC intact.
- `/etc/iwd/main.conf` is always configured with `AddressRandomization=disabled`, `DefaultInterface=brcmfmac`, and `BandModifier6GHz=0.0`.

Inside Linux, two helper commands are installed to `~/.local/bin/`:

```bash
check-wifi-mac                          # Show current, configured, and hardware MAC
set-omarchy-mac status                  # Same one-line summary
set-omarchy-mac 02:11:22:33:44:55       # Persist and apply a unicast MAC
set-omarchy-mac hw                      # Revert to /etc/aurora-wifi-mac-hw
```

Over SSH, `set-omarchy-mac` updates the config without bouncing Wi-Fi unless you pass `--force`.

## Troubleshooting & Log Dumping

### Switch to a TTY

If the greeter or Hyprland fails to start, press **`Ctrl + Option + F3`** to drop into TTY3 and log in.

### Collect Diagnostic Logs (`g.sh`)

Copy `scripts/g.sh` to your EFI partition (`/boot/efi/g.sh` in Linux, or `/Volumes/OMARCHY-EFI/g.sh` when mounted in macOS). Then run in Linux:

```bash
sudo bash /boot/efi/g.sh
```

Archives are written to `/boot/efi/logs/logs-<timestamp>.tar.gz`, rotated to keep only the **2 newest**, and skipped automatically if `/boot/efi` has less than **25 MiB** free (so kernel updates never fail from a full EFI partition). Archives larger than 25 MiB are deleted and aborted.

Enable automatic log dumping on every shutdown/reboot:

```bash
sudo bash /boot/efi/g.sh --auto
```

Disable and remove the shutdown service:

```bash
sudo bash /boot/efi/g.sh --unauto
```

## Privacy & Security

- **No personal data in repository**: Zero hardcoded MAC addresses, APFS UUIDs, Wi-Fi SSIDs, usernames, tokens, or emails inside scripts or manifests.
- **Secret-free diagnostics**: `g.sh` never reads `/etc/shadow`, `/var/lib/iwd/*.psk`, `~/.ssh`, `/etc/NetworkManager/system-connections`, browser profiles, or environment secrets.
- **Integrity verification**: Every downloaded package and the packed `omarchy-offline.tar` archive are verified with SHA-256 before installation.
- **Safe partitioning**: Transfer-partition and branding scripts verify filesystem types, roles, sealed state, and strict size limits before touching any disk.

## License

MIT — see [LICENSE](LICENSE).
