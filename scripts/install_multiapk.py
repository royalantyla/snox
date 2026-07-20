#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
install_multiapk.py
===================
Install split-APK (multi-apk) dari GitHub ke banyak device via ADB.

Dua mode:
  - device (default): TIAP DEVICE download sendiri dari GitHub, lalu install
                      via `pm install-create/write/commit`.
                      Device butuh curl/wget. Tanpa root.
  - host            : HOST download sekali, lalu `adb install-multiple` ke tiap device.
                      Device tidak perlu curl/wget.

Fitur:
  - Pilih device: menu interaktif ATAU --devices all / "serial1,serial2".
  - Install paralel (--jobs N) dengan laporan sukses/gagal per device.
  - Connect device network dari file (--devices-file).

Contoh:
  python install_multiapk.py                         # mode device, menu pilih
  python install_multiapk.py --devices all -r        # semua device, reinstall
  python install_multiapk.py --mode host --devices "emulator-5554"
  python install_multiapk.py --devices-file devices.txt
"""

import argparse
import concurrent.futures
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.request

# ============================================================
# KONFIGURASI
# ============================================================
RAW_BASE = "https://raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks"

# base apk HARUS pertama, sisanya split config.
APK_FILES = [
    "nox.apk",
    "split_config.en.apk",
    "split_config.in.apk",
    "split_config.ms.apk",
    "split_config.x86_64.apk",
    "split_config.xxhdpi.apk",
]

REMOTE_DIR = "/data/local/tmp/noxcat_apks"
# ============================================================


# ---------- util warna ----------
class C:
    CY = "\033[36m"; GR = "\033[32m"; YL = "\033[33m"; RD = "\033[31m"; RS = "\033[0m"


def _supports_color() -> bool:
    if os.name == "nt" and not os.environ.get("WT_SESSION") and not os.environ.get("ANSICON"):
        # Aktifkan ANSI di Windows 10+ conhost
        try:
            import ctypes
            k = ctypes.windll.kernel32
            k.SetConsoleMode(k.GetStdHandle(-11), 7)
            return True
        except Exception:
            return False
    return True


_COLOR = _supports_color()


def _c(color, s):
    return f"{color}{s}{C.RS}" if _COLOR else s


def info(m): print(_c(C.CY, "[INFO ] ") + m)
def ok(m):   print(_c(C.GR, "[ OK  ] ") + m)
def warn(m): print(_c(C.YL, "[WARN ] ") + m)
def err(m):  print(_c(C.RD, "[FAIL ] ") + m)


# ---------- adb helpers ----------
def adb(*args, capture=True, timeout=None):
    """Jalankan perintah adb. Return (returncode, output)."""
    cmd = ["adb", *args]
    r = subprocess.run(
        cmd,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
        text=True,
        timeout=timeout,
    )
    return r.returncode, (r.stdout or "")


def check_adb():
    from shutil import which
    if which("adb") is None:
        err("adb tidak ditemukan di PATH. Install Android Platform Tools dulu.")
        sys.exit(1)


def connect_from_file(path):
    if not os.path.isfile(path):
        err(f"devices-file '{path}' tidak ditemukan.")
        sys.exit(1)
    info(f"Menghubungkan device dari {path} ...")
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            info(f"adb connect {line}")
            adb("connect", line)
    time.sleep(2)


def list_online_devices():
    _, out = adb("devices")
    devices = []
    for line in out.splitlines()[1:]:
        parts = line.split("\t")
        if len(parts) == 2 and parts[1].strip() == "device":
            devices.append(parts[0].strip())
    return devices


# ---------- pemilihan device ----------
def select_devices(available, preset=None):
    if preset:
        p = preset.strip()
        if p.lower() == "all":
            return list(available)
        wanted = [x.strip() for x in p.split(",") if x.strip()]
        chosen = [w for w in wanted if w in available]
        missing = [w for w in wanted if w not in available]
        if missing:
            warn("Diabaikan (tidak online): " + ", ".join(missing))
        return chosen

    # menu interaktif
    print("\nDevice online:")
    for i, d in enumerate(available, 1):
        print(f"  [{i}] {d}")
    print("  [all] Semua device")
    answer = input("\nPilih device (contoh: 'all' atau '1,3' atau serial): ").strip()

    if answer == "" or answer.lower() == "all":
        return list(available)

    chosen = []
    for tok in answer.split(","):
        t = tok.strip()
        if t.isdigit():
            idx = int(t) - 1
            if 0 <= idx < len(available):
                chosen.append(available[idx])
            else:
                warn(f"Nomor di luar jangkauan: {t}")
        elif t in available:
            chosen.append(t)
        else:
            warn(f"Bukan nomor/serial valid: {t}")
    # unik, jaga urutan
    seen = set()
    return [x for x in chosen if not (x in seen or seen.add(x))]


# ---------- MODE HOST: host download + install-multiple ----------
def download_to_host(cache_dir, force=False):
    os.makedirs(cache_dir, exist_ok=True)
    local = []
    for f in APK_FILES:
        dest = os.path.join(cache_dir, f)
        url = f"{RAW_BASE}/{f}"
        if force and os.path.exists(dest):
            os.remove(dest)
        if os.path.exists(dest):
            info(f"Cache hit: {f}")
        else:
            info(f"Download: {url}")
            try:
                urllib.request.urlretrieve(url, dest)
                mb = os.path.getsize(dest) / 1024 / 1024
                ok(f"Tersimpan: {f} ({mb:.2f} MB)")
            except Exception as e:
                err(f"Gagal download {f}: {e}")
                sys.exit(1)
        local.append(dest)
    return local


def install_host(serial, local_paths, reinstall):
    args = ["-s", serial, "install-multiple"]
    if reinstall:
        args.append("-r")
    args += local_paths
    rc, out = adb(*args, timeout=600)
    success = rc == 0 and "Failure" not in out
    return serial, success, out.strip()


# ---------- MODE DEVICE: device download sendiri + pm session ----------
def build_remote_script(reinstall):
    flag = "-r" if reinstall else ""
    files = " ".join(APK_FILES)
    # Script POSIX-sh yang jalan DI device.
    return f'''set -e
DIR="{REMOTE_DIR}"
BASE="{RAW_BASE}"
FILES="{files}"
rm -rf "$DIR"; mkdir -p "$DIR"
if command -v curl >/dev/null 2>&1; then DL="curl -L -sS -o";
elif [ -x /system/bin/curl ]; then DL="/system/bin/curl -L -sS -o";
elif command -v wget >/dev/null 2>&1; then DL="wget -O";
elif command -v toybox >/dev/null 2>&1; then DL="toybox wget -O";
else echo NO_DOWNLOADER; exit 90; fi
echo ">> downloader $DL"
for f in $FILES; do
  echo ">> download $f"
  $DL "$DIR/$f" "$BASE/$f" || {{ echo "DL_FAIL $f"; exit 91; }}
done
SID=$(pm install-create {flag} 2>/dev/null | tr -dc '0-9')
[ -z "$SID" ] && {{ echo SESSION_FAIL; exit 92; }}
echo ">> session $SID"
for f in $FILES; do
  SZ=$(wc -c < "$DIR/$f" | tr -d ' ')
  echo ">> write $f ($SZ)"
  pm install-write -S "$SZ" "$SID" "$f" "$DIR/$f" >/dev/null || {{ echo "WRITE_FAIL $f"; pm install-abandon "$SID" >/dev/null 2>&1; exit 93; }}
done
echo ">> commit"
pm install-commit "$SID" || {{ echo COMMIT_FAIL; exit 94; }}
rm -rf "$DIR"
echo INSTALL_OK
'''


def install_device(serial, remote_script, live=False):
    if live:
        # Streaming: tampilkan output device secara real-time (untuk 1 device / serial-mode).
        proc = subprocess.Popen(
            ["adb", "-s", serial, "shell", remote_script],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1,
        )
        lines = []
        for line in proc.stdout:
            line = line.rstrip("\n")
            lines.append(line)
            print(f"  {_c(C.CY, serial)} | {line}")
        proc.wait()
        out = "\n".join(lines)
    else:
        _, out = adb("-s", serial, "shell", remote_script, timeout=600)
    success = "INSTALL_OK" in out
    return serial, success, out.strip()


def diagnose(out):
    if "NO_DOWNLOADER" in out:
        warn("  Device tak punya curl/wget. Coba --mode host.")
    if "DL_FAIL" in out:
        warn("  Gagal download dari GitHub (cek internet device / URL).")
    if "SESSION_FAIL" in out:
        warn("  Gagal buat install session (pm install-create).")
    if "WRITE_FAIL" in out:
        warn("  Gagal menulis apk ke session.")
    if "NO_MATCHING_ABIS" in out or "res=-113" in out:
        warn("  ABI MISMATCH: APK ini hanya berisi native lib x86_64, tapi device ini")
        warn("  kemungkinan arm64-v8a. Butuh split_config.arm64_v8a.apk + lib/arm64-v8a/.")
        warn("  Tidak bisa diperbaiki lewat script; sediakan APK arm64 di repo.")
    elif "COMMIT_FAIL" in out:
        warn("  Commit gagal (signature/versi bentrok? coba -r).")


# ---------- main ----------
def main():
    ap = argparse.ArgumentParser(
        description="Install multi-apk dari GitHub ke banyak device via ADB.")
    ap.add_argument("--mode", choices=["device", "host"], default="device",
                    help="device: tiap device download sendiri (default). host: host download lalu install-multiple.")
    ap.add_argument("--devices", help="'all' atau daftar serial dipisah koma (skip menu).")
    ap.add_argument("--devices-file", help="File IP:PORT device network untuk adb connect.")
    ap.add_argument("-r", "--reinstall", action="store_true", help="Reinstall (keep data).")
    ap.add_argument("-j", "--jobs", type=int, default=8, help="Maks install paralel (default 8).")
    ap.add_argument("-s", "--serial-mode", action="store_true", help="Jalankan satu per satu (tanpa paralel).")
    ap.add_argument("--force-download", action="store_true", help="[mode host] paksa download ulang.")
    ap.add_argument("--cache-dir", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "apk_cache"),
                    help="[mode host] folder cache apk.")
    args = ap.parse_args()

    check_adb()

    if args.devices_file:
        connect_from_file(args.devices_file)

    available = list_online_devices()
    if not available:
        err("Tidak ada device online. Cek 'adb devices'.")
        sys.exit(1)

    targets = select_devices(available, args.devices)
    if not targets:
        err("Tidak ada device terpilih. Batal.")
        sys.exit(1)
    ok(f"{len(targets)} device dipilih: {', '.join(targets)}")

    # siapkan task sesuai mode
    if args.mode == "host":
        local_paths = download_to_host(args.cache_dir, args.force_download)
        task = lambda d: install_host(d, local_paths, args.reinstall)
    else:
        remote_script = build_remote_script(args.reinstall)

    # jalankan
    results = []
    run_live = args.serial_mode or len(targets) == 1
    if not run_live:
        info(f"Menjalankan paralel (maks {args.jobs} device)...")
        info("Output live dimatikan saat paralel; hasil muncul per device setelah selesai.")
        if args.mode == "host":
            task = lambda d: install_host(d, local_paths, args.reinstall)
        else:
            task = lambda d: install_device(d, remote_script)
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
            futs = {ex.submit(task, d): d for d in targets}
            for fut in concurrent.futures.as_completed(futs):
                results.append(fut.result())
    else:
        # 1 device / serial-mode: tampilkan progres live supaya tidak terlihat "diam".
        for d in targets:
            info(f"Task di {d} (progres live di bawah)...")
            if args.mode == "host":
                results.append(install_host(d, local_paths, args.reinstall))
            else:
                results.append(install_device(d, remote_script, live=True))

    # laporan
    print("\n" + "=" * 39)
    ok_count = 0
    for serial, success, out in sorted(results, key=lambda x: x[0]):
        if success:
            ok(f"{serial} -> Install OK")
            ok_count += 1
        else:
            err(f"{serial} -> Gagal")
            diagnose(out)
            tail = "\n".join(out.splitlines()[-8:])
            if tail:
                print(_c("\033[90m", tail) if _COLOR else tail)
    print("=" * 39)
    total = len(results)
    line = f"Berhasil: {ok_count} / {total} device"
    print(_c(C.GR, line) if ok_count == total else _c(C.YL, line))

    sys.exit(0 if ok_count == total else 2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        err("Dibatalkan user.")
        sys.exit(130)
