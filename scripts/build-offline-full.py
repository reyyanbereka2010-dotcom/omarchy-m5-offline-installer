#!/usr/bin/env python3
"""Build and SHA-256 verify a 100% offline Omarchy 4.6.1 + Extras bundle for Aurora M5 (aarch64)."""
import hashlib
import os
import re
import shutil
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

REPOS = [
    ("aurora", "https://aurorasilicon.org/alarm-aurora/testing/aarch64"),
    ("omarchy", "https://pkgs.omarchy.org/stable/aarch64"),
    ("core", "https://ca.us.mirror.archlinuxarm.org/aarch64/core"),
    ("extra", "https://ca.us.mirror.archlinuxarm.org/aarch64/extra"),
    ("alarm", "https://ca.us.mirror.archlinuxarm.org/aarch64/alarm"),
]
REPO_RANK = {name: i for i, (name, _) in enumerate(REPOS)}

# Cross-repo precedence overrides (default priority is REPOS order above).
OMARCHY_OVER_AURORA = {"aurora-audio", "alsa-ucm-conf-aurora"}
# extra/hyprland 0.57.2-4 links libhyprgraphics.so=7-64 (matching extra/hyprgraphics 0.8.0-1
# and extra/hyprtoolkit 0.8.0-1); omarchy/hyprland 0.57.2-12.1 required libhyprgraphics.so=6-64.
EXTRA_OVER_OMARCHY = {"hyprland"}

# Aurora M5 kernel/boot/firmware/GPU/hardware packages excluded from the bundle.
# Their transitive dependencies are NOT excluded, so the bundle stays fully self-contained.
# Keep mesa-aurora and vulkan-aurora here because aurora-flatpak-gl exact-pins them.
PROTECTED_HW = {
    "linux-aurora", "uboot-aurora", "aurora-boot", "aurora-firstboot", "aurora-userpages",
    "aurora-firmware", "aurora-wifi-firmware", "linux-firmware", "aurora-flatpak-gl",
    "mesa-aurora-fex-guest", "mesa-aurora", "vulkan-aurora", "networkmanager-aurora",
    "upower-aurora", "alsa-utils-aurora", "xorg-xwayland-aurora", "libfprint-aurora",
    "aurora-sep", "aurora-sep-sk", "aurora-sep-luks", "aurora-fido", "aurora-bless",
    "aurora-nvram", "aurora-btsync", "aurora-wifisync", "aurora-panel-nits",
    "aurora-camera-denoise", "aurora-kbd-light", "aurora-system-fixes", "aurora-logos",
    "aurora-keyring", "asahi-alarm-keyring", "avd-fw", "libva-v4l2_request-avd",
    "tiny-dfr", "aura", "lzfse",
}

PREFERRED = {
    "networkmanager": "networkmanager-aurora",
    "upower": "upower-aurora",
    "alsa-utils": "alsa-utils-aurora",
    "xorg-xwayland": "xorg-xwayland-aurora",
    "mesa": "mesa-aurora",
    "opengl-driver": "mesa-aurora",
    "vulkan-driver": "vulkan-aurora",
    "asahi-audio": "aurora-audio",
    "alsa-ucm-conf-asahi": "alsa-ucm-conf-aurora",
    "jack": "pipewire-jack",
    "libjack.so": "pipewire-jack",
    "ttf-font": "noto-fonts",
    "ttf-font-nerd": "ttf-jetbrains-mono-nerd-basic",
    "emoji-font": "noto-fonts-emoji",
    "dbus-units": "dbus-broker-units",
    "awk": "gawk",
    "sh": "bash",
    "iptables": "iptables",
    "iptables-nft": "iptables",
    "tessdata": "tesseract-data-eng",
    "power-profiles-daemon": "omarchy-power-profiles-daemon",
    "java-runtime": "jre-openjdk",
    "mime-types": "mailcap",
    "sdl2": "sdl2-compat",
    "libgl": "libglvnd",
    "libegl": "libglvnd",
    "libgles": "libglvnd",
}

CORE_ROOTS = [
    "omarchy", "omarchy-settings", "omarchy-keyring", "omarchy-mac", "iwd", "ell",
    "speakersafetyd", "speakerguardd", "hyprland", "aquamarine", "wlroots0.20",
    "quickshell", "greetd", "omarchy-hyprland-titlebars", "qtengine", "uwsm", "seatd",
    "sway", "plymouth", "xdg-desktop-portal-hyprland", "xdg-desktop-portal-gtk",
    "owe", "owe-lockfeed", "omarchy-themes-backgrounds", "omarchy-themes-intros",
    "omarchy-themes-loops", "omarchy-screensaver", "omarchy-tiny-background", "aether",
    "ttf-jetbrains-mono-nerd-basic", "google-chrome", "foot", "ghostty", "xdg-terminal-exec",
    "folio", "omarchy-control", "omarchy-nvim", "neovim", "omacalc", "omacut", "omaview",
    "omawrite", "omasnap", "omarchy-power-profiles-daemon", "omarchy-zsh",
    "noto-fonts", "noto-fonts-emoji", "woff2-font-awesome", "adwaita-cursors",
    "gnome-themes-extra", "qt6-multimedia", "qt6-imageformats", "wf-recorder", "widevine",
    "iptables", "pipewire-jack", "gst-plugin-pipewire", "zram-generator",
]

# Explicit audio/hyprland targets written to CORE_LIST.txt alongside CORE_ROOTS.
# Base libs (glibc, systemd, openssl, bash, etc.) remain in pkgs/ for pacman to upgrade
# only when demanded by a dependency constraint, instead of marking them explicitly installed.
CORE_EXPLICIT_PINS = [
    "aurora-audio", "alsa-ucm-conf-aurora", "speakersafetyd", "speakerguardd",
    "omarchy-power-profiles-daemon", "hyprgraphics", "hyprland",
    "pipewire", "libpipewire", "wireplumber", "libwireplumber",
    "pipewire-audio", "pipewire-alsa", "pipewire-pulse", "alsa-card-profiles",
    "gst-plugin-pipewire",
]

EXTRA_ROOTS = [
    "omarchy-amiga-screensaver", "yaru-icon-theme", "yaru-gtk-theme", "yaru-sound-theme",
    "maplemono-nf-cn-basic", "ttf-ia-writer", "learn-omarchy", "omareel", "omaroll",
    "omakeyboard", "omarchy-speedtest", "cliamp", "disktree-bin", "fantasi", "flowtunes",
    "gliff", "herdr", "hype", "monologue", "obsidian", "libreoffice-fresh", "localsend",
    "papers", "pinta", "plain", "signed", "ttfx", "gnome-disk-utility", "walker",
    "firefox", "evince", "blueman", "gvfs", "gvfs-mtp", "gvfs-smb", "ntfs-3g",
    "exfatprogs", "mesa-utils", "vulkan-tools", "flatpak", "zed", "omazed",
    "visual-studio-code-bin", "omadesign-bin", "omafeed", "omakade", "omacharts",
    "omarchy-billboard-generator", "ufw", "ufw-docker", "tesseract", "tesseract-data-eng",
    "qrencode", "zbar", "imagemagick", "mpv", "ffmpeg", "lazygit",
    "fcitx5", "fcitx5-gtk", "fcitx5-qt", "bluez-tools", "gnome-keyring", "libsecret",
    "udisks2", "hyprsunset", "hyprland-preview-share-picker", "wtype", "socat",
    "inotify-tools", "pacman-contrib", "gum", "git", "yt-dlp", "tldr",
]

REPO_ROOT = Path(__file__).resolve().parent.parent
REPO_DBS_DIR = Path(os.environ.get("REPO_DBS_DIR", str(REPO_ROOT / "work" / "repo-dbs"))).expanduser()
_OLD_CACHE_ENV = os.environ.get("OLD_CACHE", "").strip()
OLD_CACHE = Path(_OLD_CACHE_ENV).expanduser() if _OLD_CACHE_ENV else None
OUT_DIR = Path(os.environ.get("OUT_DIR", str(Path.home() / "Downloads" / "Omarchy-Offline-Full"))).expanduser()
PKGS_OUT = OUT_DIR / "pkgs"
_WIFI_EFI_ENV = os.environ.get("WIFI_EFI_DIR", "").strip()
WIFI_EFI_DIR = Path(_WIFI_EFI_ENV).expanduser() if _WIFI_EFI_ENV else None

DEP_RE = re.compile(r"^([^<>=]+?)(>=|<=|=|>|<)(.+)$")


def parse_kv(text: str, d: dict) -> None:
    key = None
    for line in text.splitlines():
        if line.startswith("%") and line.endswith("%"):
            key = line[1:-1]
            d.setdefault(key, [])
        elif line == "":
            key = None
        elif key is not None:
            d[key].append(line)


def parse_evr(ver: str):
    epoch = "0"
    if ":" in ver:
        epoch, ver = ver.split(":", 1)
    if "-" in ver:
        pkgver, pkgrel = ver.rsplit("-", 1)
    else:
        pkgver, pkgrel = ver, None
    return epoch, pkgver, pkgrel


def rpmvercmp(a: str, b: str) -> int:
    if a == b:
        return 0
    i = j = 0
    la, lb = len(a), len(b)
    while i < la and j < lb:
        i0, j0 = i, j
        while i < la and not a[i].isalnum():
            i += 1
        while j < lb and not b[j].isalnum():
            j += 1
        if i == la or j == lb:
            break
        if (i - i0) != (j - j0):
            return 1 if (i - i0) > (j - j0) else -1
        is_num = a[i].isdigit()
        i1 = i
        j1 = j
        if is_num:
            while i1 < la and a[i1].isdigit():
                i1 += 1
            while j1 < lb and b[j1].isdigit():
                j1 += 1
        else:
            while i1 < la and a[i1].isalpha():
                i1 += 1
            while j1 < lb and b[j1].isalpha():
                j1 += 1
        seg_a = a[i:i1]
        seg_b = b[j:j1]
        if not seg_b:
            return 1 if is_num else -1
        if is_num:
            sa = seg_a.lstrip("0") or "0"
            sb = seg_b.lstrip("0") or "0"
            if len(sa) != len(sb):
                return 1 if len(sa) > len(sb) else -1
            if sa != sb:
                return 1 if sa > sb else -1
        else:
            if seg_a != seg_b:
                return 1 if seg_a > seg_b else -1
        i, j = i1, j1
    if i == la and j == lb:
        return 0
    if i == la:
        return 1 if b[j].isalpha() else -1
    return -1 if a[i].isalpha() else 1


def vercmp(a: str, b: str) -> int:
    if a == b:
        return 0
    ea, va, ra = parse_evr(a)
    eb, vb, rb = parse_evr(b)
    r = rpmvercmp(ea, eb)
    if r != 0:
        return r
    r = rpmvercmp(va, vb)
    if r != 0:
        return r
    if ra is None or rb is None:
        return 0
    return rpmvercmp(ra, rb)


def parse_dep(s: str):
    s = s.strip()
    m = DEP_RE.match(s)
    if not m:
        return s, None, None
    return m.group(1).strip(), m.group(2), m.group(3).strip()


def dep_satisfied_by_ver(op, req_ver, prov_ver) -> bool:
    if op is None:
        return True
    if prov_ver is None:
        return False
    c = vercmp(prov_ver, req_ver)
    if op == "=":
        return c == 0
    if op == ">=":
        return c >= 0
    if op == "<=":
        return c <= 0
    if op == ">":
        return c > 0
    if op == "<":
        return c < 0
    return False


def pkg_provides_map(pkg: dict):
    """Yield (cap_name, prov_ver_or_None) for a package's name and PROVIDES."""
    yield pkg["name"], pkg["ver"]
    for rp in pkg["raw_provides"]:
        if "=" in rp:
            pn, pv = rp.split("=", 1)
            yield pn.strip(), pv.strip()
        else:
            yield rp.strip(), None


def pkg_satisfies(pkg: dict, dname: str, op, req_ver) -> bool:
    if pkg["name"] == dname and dep_satisfied_by_ver(op, req_ver, pkg["ver"]):
        return True
    for pn, pv in pkg["parsed_provides"]:
        if pn == dname and dep_satisfied_by_ver(op, req_ver, pv):
            return True
    return False


def load_repos():
    REPO_DBS_DIR.mkdir(parents=True, exist_ok=True)
    pkgs = {}
    for rname, base_url in REPOS:
        db_path = REPO_DBS_DIR / f"{rname}.db"
        if not db_path.exists() or db_path.stat().st_size == 0:
            url = f"{base_url}/{rname}.db"
            print(f"Downloading {rname}.db...")
            data = urllib.request.urlopen(
                urllib.request.Request(url, headers={"User-Agent": "curl/8.0"}), timeout=30
            ).read()
            db_path.write_bytes(data)
        out_dir = tempfile.mkdtemp()
        try:
            subprocess.run(["bsdtar", "-xf", str(db_path), "-C", out_dir], check=True)
            for entry in os.listdir(out_dir):
                ep = os.path.join(out_dir, entry)
                if not os.path.isdir(ep):
                    continue
                d = {}
                for fn in ("desc", "depends"):
                    fp = os.path.join(ep, fn)
                    if os.path.isfile(fp):
                        parse_kv(Path(fp).read_text(errors="replace"), d)
                if "NAME" not in d:
                    continue
                name = d["NAME"][0]
                if name in pkgs:
                    existing_repo = pkgs[name]["repo"]
                    override = (
                        (name in OMARCHY_OVER_AURORA and rname == "omarchy" and existing_repo == "aurora")
                        or (name in EXTRA_OVER_OMARCHY and rname == "extra" and existing_repo == "omarchy")
                    )
                    if not override:
                        continue
                raw_deps = [x.strip() for x in d.get("DEPENDS", []) if x.strip()]
                raw_provides = [x.strip() for x in d.get("PROVIDES", []) if x.strip()]
                raw_conflicts = [x.strip() for x in d.get("CONFLICTS", []) if x.strip()]
                parsed_provides = []
                for rp in raw_provides:
                    if "=" in rp:
                        pn, pv = rp.split("=", 1)
                        parsed_provides.append((pn.strip(), pv.strip()))
                    else:
                        parsed_provides.append((rp.strip(), None))
                pkgs[name] = {
                    "repo": rname,
                    "base_url": base_url,
                    "name": name,
                    "ver": d["VERSION"][0],
                    "filename": d["FILENAME"][0],
                    "csize": int(d.get("CSIZE", ["0"])[0]),
                    "sha256": d.get("SHA256SUM", [""])[0].strip(),
                    "raw_deps": raw_deps,
                    "raw_provides": raw_provides,
                    "parsed_provides": parsed_provides,
                    "raw_conflicts": raw_conflicts,
                }
        finally:
            shutil.rmtree(out_dir, ignore_errors=True)

    # Build provider index after overrides so stale overridden provides cannot leak.
    provides = defaultdict(list)
    for name in sorted(pkgs, key=lambda n: (REPO_RANK[pkgs[n]["repo"]], n)):
        p = pkgs[name]
        seen = {name}
        provides[name].append(name)
        for pn, _ in p["parsed_provides"]:
            if pn not in seen:
                seen.add(pn)
                provides[pn].append(name)
    return pkgs, provides


def resolve_strict(pkgs, provides, roots, pre_installed=None):
    installed = dict(pre_installed or {})
    added, missing = [], []
    # Index installed capabilities -> list of (pkg_name, prov_ver_or_None)
    inst_caps = defaultdict(list)
    for p in installed.values():
        if p is not None:
            for pn, pv in pkg_provides_map(p):
                inst_caps[pn].append((p["name"], pv))

    def is_satisfied(dname, op, req_ver):
        for _, pv in inst_caps.get(dname, ()):
            if dep_satisfied_by_ver(op, req_ver, pv):
                return True
        if op is None and dname in installed and installed[dname] is None:
            return True
        return False

    def pick_candidate(dname, op, req_ver):
        pref = PREFERRED.get(dname)
        if pref and pref in pkgs and pkg_satisfies(pkgs[pref], dname, op, req_ver):
            return pkgs[pref]
        direct = pkgs.get(dname)
        if direct and pkg_satisfies(direct, dname, op, req_ver):
            return direct
        for cname in provides.get(dname, ()):
            cand = pkgs[cname]
            if pkg_satisfies(cand, dname, op, req_ver):
                return cand
        return None

    stack = [("root", r) for r in reversed(roots)]
    while stack:
        requester, raw_dep = stack.pop()
        dname, op, req_ver = parse_dep(raw_dep)
        if is_satisfied(dname, op, req_ver):
            continue
        p = pick_candidate(dname, op, req_ver)
        if not p:
            missing.append((requester, raw_dep))
            continue
        if p["name"] in installed:
            if not is_satisfied(dname, op, req_ver):
                missing.append((requester, raw_dep))
            continue
        installed[p["name"]] = p
        for pn, pv in pkg_provides_map(p):
            inst_caps[pn].append((p["name"], pv))
        added.append(p)
        for dep in reversed(p["raw_deps"]):
            dn, dop, dv = parse_dep(dep)
            if not is_satisfied(dn, dop, dv):
                stack.append((p["name"], dep))
    return installed, added, missing


def verify_closure(added_by_name: dict, protected_map: dict):
    """Verify every dependency and conflict strictly using vercmp."""
    # Build capability index across bundled + protected packages
    all_caps = defaultdict(list)
    for p in list(added_by_name.values()) + list(protected_map.values()):
        if p is None:
            continue
        for pn, pv in pkg_provides_map(p):
            all_caps[pn].append((p["name"], pv))

    unsatisfied = []
    for p in sorted(added_by_name.values(), key=lambda x: x["name"]):
        for raw_dep in p["raw_deps"]:
            dname, op, req_ver = parse_dep(raw_dep)
            ok = any(dep_satisfied_by_ver(op, req_ver, pv) for _, pv in all_caps.get(dname, ()))
            if not ok and op is None and dname in protected_map:
                ok = True
            if not ok:
                unsatisfied.append((p["name"], raw_dep))

    conflicts = []
    bundled_caps = defaultdict(list)
    for p in added_by_name.values():
        for pn, pv in pkg_provides_map(p):
            bundled_caps[pn].append((p["name"], pv))

    for p in sorted(added_by_name.values(), key=lambda x: x["name"]):
        for raw_conf in p["raw_conflicts"]:
            cname, cop, cver = parse_dep(raw_conf)
            for other_name, pv in bundled_caps.get(cname, ()):
                if other_name != p["name"] and dep_satisfied_by_ver(cop, cver, pv):
                    conflicts.append((p["name"], raw_conf, other_name))
            for other_name, pv in all_caps.get(cname, ()):
                if other_name in protected_map and other_name != p["name"] and dep_satisfied_by_ver(cop, cver, pv):
                    conflicts.append((p["name"], raw_conf, f"PROTECTED:{other_name}"))

    return unsatisfied, conflicts


def download_one(pkg):
    fn = pkg["filename"]
    url = f"{pkg['base_url']}/{urllib.parse.quote(fn, safe='')}"
    dest = PKGS_OUT / fn
    expected_sha = pkg["sha256"]
    if not expected_sha:
        raise RuntimeError(f"Missing SHA256SUM in DB for {pkg['repo']}/{fn}")

    if dest.exists() and hashlib.sha256(dest.read_bytes()).hexdigest() == expected_sha:
        return pkg["name"], fn, dest.stat().st_size, "cached"

    if OLD_CACHE is not None:
        old_file = OLD_CACHE / fn
        if old_file.exists() and hashlib.sha256(old_file.read_bytes()).hexdigest() == expected_sha:
            shutil.copy2(old_file, dest)
            old_sig = OLD_CACHE / (fn + ".sig")
            if old_sig.exists():
                shutil.copy2(old_sig, PKGS_OUT / (fn + ".sig"))
            return pkg["name"], fn, dest.stat().st_size, "reused"

    last_err = None
    for _ in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "curl/8.0"})
            data = urllib.request.urlopen(req, timeout=120).read()
            got = hashlib.sha256(data).hexdigest()
            if got != expected_sha:
                raise RuntimeError(f"SHA256 mismatch for {fn}: expected {expected_sha}, got {got}")
            dest.write_bytes(data)
            break
        except Exception as e:
            last_err = e
    else:
        raise RuntimeError(f"Failed downloading {url}: {last_err}")

    sig_dest = PKGS_OUT / (fn + ".sig")
    try:
        sreq = urllib.request.Request(url + ".sig", headers={"User-Agent": "curl/8.0"})
        sdata = urllib.request.urlopen(sreq, timeout=20).read()
        if sdata:
            sig_dest.write_bytes(sdata)
    except Exception:
        pass

    return pkg["name"], fn, dest.stat().st_size, "downloaded"


def dedup_preserve(items):
    seen, out = set(), []
    for x in items:
        if x not in seen:
            seen.add(x)
            out.append(x)
    return out


def main():
    pkgs, provides = load_repos()
    print(f"Loaded {len(pkgs)} unique packages across {len(REPOS)} repos.")
    print(
        "Key overrides: "
        + ", ".join(
            f"{k}={pkgs[k]['repo']}/{pkgs[k]['ver']}"
            for k in sorted(OMARCHY_OVER_AURORA | EXTRA_OVER_OMARCHY)
            if k in pkgs
        )
    )

    # Seed ONLY the 37 protected Aurora hardware/kernel packages (NOT their transitive deps).
    protected_map = {name: pkgs.get(name) for name in sorted(PROTECTED_HW)}
    missing_prot = [n for n, p in protected_map.items() if p is None]
    if missing_prot:
        print(f"Note: PROTECTED_HW names absent from sync DBs (treated as present unversioned): {missing_prot}")

    core_targets = dedup_preserve(CORE_ROOTS + CORE_EXPLICIT_PINS)
    core_installed, core_added, core_missing = resolve_strict(pkgs, provides, core_targets, protected_map)
    if core_missing:
        raise RuntimeError(f"Unsatisfied CORE deps: {core_missing}")

    avail_extra_roots = [r for r in EXTRA_ROOTS if r in pkgs or r in provides]
    skipped_roots = [r for r in EXTRA_ROOTS if r not in pkgs and r not in provides]
    if skipped_roots:
        print(f"Skipped unavailable EXTRA_ROOTS: {skipped_roots}")

    _, extra_added, extra_missing = resolve_strict(pkgs, provides, avail_extra_roots, core_installed)
    if extra_missing:
        raise RuntimeError(f"Unsatisfied EXTRA deps: {extra_missing}")

    added_by_name = {}
    for p in core_added + extra_added:
        added_by_name[p["name"]] = p
    all_added = list(added_by_name.values())

    # Guard against accidentally bundling any PROTECTED_HW package
    leaked_hw = sorted(set(added_by_name) & PROTECTED_HW)
    if leaked_hw:
        raise RuntimeError(f"PROTECTED_HW packages leaked into bundle: {leaked_hw}")

    # Strict fatal post-check across the entire selected bundle
    unsatisfied, conflicts = verify_closure(added_by_name, protected_map)
    if unsatisfied:
        raise RuntimeError(f"Fatal: {len(unsatisfied)} unsatisfied deps in final bundle: {unsatisfied[:20]}")
    if conflicts:
        raise RuntimeError(f"Fatal: {len(conflicts)} internal/protected conflicts in final bundle: {conflicts[:20]}")

    # Validate explicit target lists resolve strictly to bundled package names
    core_list = dedup_preserve(core_targets)
    missing_core_list = [x for x in core_list if x not in added_by_name]
    if missing_core_list:
        raise RuntimeError(f"CORE_LIST.txt entries missing from bundle: {missing_core_list}")

    extra_list = dedup_preserve(avail_extra_roots)
    missing_extra_list = [x for x in extra_list if x not in added_by_name]
    if missing_extra_list:
        raise RuntimeError(f"EXTRA_LIST.txt entries missing from bundle: {missing_extra_list}")

    total_bytes = sum(p["csize"] for p in all_added)
    total_mib = total_bytes / (1024 * 1024)
    print(
        f"Verified closure: Core added={len(core_added)} (explicit={len(core_list)}) | "
        f"Extra added={len(extra_added)} (explicit={len(extra_list)}) | "
        f"Total unique={len(all_added)} ({total_mib:.1f} MiB / {total_bytes} B)"
    )

    # Check FAT32 headroom before downloading/writing
    if total_bytes >= 4_294_967_295 - 50 * 1024 * 1024:
        raise RuntimeError(f"Bundle payload {total_bytes} B is too close to FAT32 4 GiB limit!")

    PKGS_OUT.mkdir(parents=True, exist_ok=True)
    expected_files = {p["filename"] for p in all_added} | {p["filename"] + ".sig" for p in all_added}
    removed = 0
    for old in PKGS_OUT.iterdir():
        if old.is_file() and old.name not in expected_files and not old.name.endswith(".txt"):
            old.unlink()
            removed += 1
    if removed:
        print(f"Removed {removed} stale package/sig file(s) from {PKGS_OUT}")

    with ThreadPoolExecutor(max_workers=8) as pool:
        futs = [pool.submit(download_one, p) for p in all_added]
        for i, fut in enumerate(as_completed(futs), 1):
            name, fn, sz, status = fut.result()
            if i % 50 == 0 or i == len(all_added):
                print(f"  [{i}/{len(all_added)}] {status}: {fn} ({sz} bytes)")

    # Write SHA256SUMS.txt, manifest.txt, CORE_LIST.txt, EXTRA_LIST.txt
    sha_lines = []
    manifest_lines = [f"# Full 100% Offline Omarchy 4.6.1 Bundle ({len(all_added)} packages)"]
    for p in sorted(all_added, key=lambda x: x["filename"]):
        fp = PKGS_OUT / p["filename"]
        got = hashlib.sha256(fp.read_bytes()).hexdigest()
        if got != p["sha256"]:
            raise RuntimeError(f"Final SHA-256 check failed for {p['filename']}")
        sha_lines.append(f"{got}  {p['filename']}")
        manifest_lines.append(f"{p['repo']}\t{p['name']}\t{p['ver']}\t{p['filename']}\t{p['sha256']}")

    (PKGS_OUT / "SHA256SUMS.txt").write_text("\n".join(sha_lines) + "\n")
    (OUT_DIR / "manifest.txt").write_text("\n".join(manifest_lines) + "\n")
    (OUT_DIR / "CORE_LIST.txt").write_text("\n".join(core_list) + "\n")
    (OUT_DIR / "EXTRA_LIST.txt").write_text("\n".join(extra_list) + "\n")

    # Optionally stage tiny offline Wi-Fi/iwd/keyring folder (fits on small EFI partition)
    if WIFI_EFI_DIR is not None:
        WIFI_EFI_DIR.mkdir(parents=True, exist_ok=True)
        for old in WIFI_EFI_DIR.iterdir():
            if old.is_file():
                old.unlink()
        for wname in ("iwd", "ell", "omarchy-keyring"):
            wp = added_by_name.get(wname) or pkgs.get(wname)
            if wp and (PKGS_OUT / wp["filename"]).is_file():
                shutil.copy2(PKGS_OUT / wp["filename"], WIFI_EFI_DIR / wp["filename"])
                print(f"Copied to wifi-offline: {wp['filename']}")

    print(f"SUCCESS: {OUT_DIR} ready ({len(all_added)} packages, {total_mib:.1f} MiB)")


if __name__ == "__main__":
    main()
