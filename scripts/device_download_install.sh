#!/usr/bin/env bash
# ============================================================
# device_download_install.sh
# Tiap DEVICE download split-APK sendiri dari GitHub, lalu
# install lewat pm session. Bisa pilih SEMUA / device tertentu.
#
# Alur (Opsi B - device download sendiri):
#   1. Host deteksi device online (adb devices).
#   2. User pilih device: 'all' atau nomor/serial.
#   3. Tiap device (via adb shell):
#        curl/wget download apk -> pm install-create/write/commit -> bersihkan.
#   4. Bisa paralel.
#
# Device HARUS punya curl (Android 7+) atau toybox wget. Tanpa root.
#
# Pemakaian:
#   ./device_download_install.sh                 # menu interaktif
#   ./device_download_install.sh -d all -r       # semua device, reinstall
#   ./device_download_install.sh -d "192.168.1.50:5555,emulator-5554"
#
# Opsi:
#   -d LIST   'all' atau daftar serial dipisah koma (skip menu)
#   -f FILE   file IP:PORT device network untuk adb connect
#   -r        reinstall (keep data)
#   -j N      maks paralel (default 8)
#   -s        mode serial (tanpa paralel)
# ============================================================
set -euo pipefail

# ---------------- KONFIGURASI ----------------
RAW_BASE="https://raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks"
APK_FILES=(
    "nox.apk"
    "split_config.en.apk"
    "split_config.in.apk"
    "split_config.ms.apk"
    "split_config.x86_64.apk"
    "split_config.xxhdpi.apk"
)
REMOTE_DIR="/data/local/tmp/noxcat_apks"
# ---------------------------------------------

DEVSEL=""; DEVICES_FILE=""; REINSTALL=""; MAX_PAR=8; PARALLEL=1
while getopts "d:f:rj:s" opt; do
    case "$opt" in
        d) DEVSEL="$OPTARG" ;;
        f) DEVICES_FILE="$OPTARG" ;;
        r) REINSTALL="-r" ;;
        j) MAX_PAR="$OPTARG" ;;
        s) PARALLEL=0 ;;
        *) echo "Opsi tidak dikenal"; exit 1 ;;
    esac
done

info() { echo -e "\033[36m[INFO ]\033[0m $*"; }
ok()   { echo -e "\033[32m[ OK  ]\033[0m $*"; }
warn() { echo -e "\033[33m[WARN ]\033[0m $*"; }
err()  { echo -e "\033[31m[FAIL ]\033[0m $*"; }

command -v adb >/dev/null 2>&1 || { err "adb tidak ditemukan di PATH."; exit 1; }

# 1. Connect device network (opsional)
if [[ -n "$DEVICES_FILE" ]]; then
    [[ -f "$DEVICES_FILE" ]] || { err "File '$DEVICES_FILE' tidak ada."; exit 1; }
    info "Menghubungkan device dari $DEVICES_FILE ..."
    while IFS= read -r line; do
        line="$(echo "$line" | xargs)"
        [[ -z "$line" || "$line" == \#* ]] && continue
        adb connect "$line" >/dev/null || true
    done < "$DEVICES_FILE"
    sleep 2
fi

# 2. Daftar device online
mapfile -t ALL < <(adb devices | awk 'NR>1 && $2=="device" {print $1}')
[[ ${#ALL[@]} -eq 0 ]] && { err "Tidak ada device online."; exit 1; }

# 3. Pilih device
TARGETS=()
select_devices() {
    if [[ -n "$DEVSEL" ]]; then
        if [[ "${DEVSEL,,}" == "all" ]]; then TARGETS=("${ALL[@]}"); return; fi
        IFS=',' read -ra want <<< "$DEVSEL"
        for w in "${want[@]}"; do
            w="$(echo "$w" | xargs)"
            if printf '%s\n' "${ALL[@]}" | grep -qx "$w"; then TARGETS+=("$w");
            else warn "Diabaikan (tidak online): $w"; fi
        done
        return
    fi
    echo ""; echo "Device online:"
    for i in "${!ALL[@]}"; do printf "  [%d] %s\n" "$((i+1))" "${ALL[$i]}"; done
    echo "  [all] Semua device"
    read -rp $'\nPilih device (contoh: all / 1,3 / serial): ' inp
    if [[ -z "$inp" || "${inp,,}" == "all" ]]; then TARGETS=("${ALL[@]}"); return; fi
    IFS=',' read -ra toks <<< "$inp"
    for t in "${toks[@]}"; do
        t="$(echo "$t" | xargs)"
        if [[ "$t" =~ ^[0-9]+$ ]]; then
            idx=$((t-1))
            if (( idx>=0 && idx<${#ALL[@]} )); then TARGETS+=("${ALL[$idx]}"); else warn "Nomor di luar jangkauan: $t"; fi
        elif printf '%s\n' "${ALL[@]}" | grep -qx "$t"; then TARGETS+=("$t");
        else warn "Bukan nomor/serial valid: $t"; fi
    done
}
select_devices
[[ ${#TARGETS[@]} -eq 0 ]] && { err "Tidak ada device terpilih. Batal."; exit 1; }
# unik
mapfile -t TARGETS < <(printf '%s\n' "${TARGETS[@]}" | awk '!seen[$0]++')
ok "${#TARGETS[@]} device dipilih: ${TARGETS[*]}"

# 4. Remote script (dijalankan DI device)
FILE_LIST="${APK_FILES[*]}"
read -r -d '' REMOTE <<EOF || true
set -e
DIR="$REMOTE_DIR"
BASE="$RAW_BASE"
FILES="$FILE_LIST"
rm -rf "\$DIR"; mkdir -p "\$DIR"
if command -v curl >/dev/null 2>&1; then DL="curl -L -sS -o";
elif [ -x /system/bin/curl ]; then DL="/system/bin/curl -L -sS -o";
elif command -v wget >/dev/null 2>&1; then DL="wget -O";
elif command -v toybox >/dev/null 2>&1; then DL="toybox wget -O";
else echo "NO_DOWNLOADER"; exit 90; fi
echo ">> Downloader: \$DL"
for f in \$FILES; do
  echo ">> download \$f"
  \$DL "\$DIR/\$f" "\$BASE/\$f" || { echo "DL_FAIL \$f"; exit 91; }
done
SID=\$(pm install-create $REINSTALL 2>/dev/null | tr -dc '0-9')
[ -z "\$SID" ] && { echo "SESSION_FAIL"; exit 92; }
echo ">> session \$SID"
for f in \$FILES; do
  SZ=\$(wc -c < "\$DIR/\$f" | tr -d ' ')
  echo ">> write \$f (\$SZ bytes)"
  pm install-write -S "\$SZ" "\$SID" "\$f" "\$DIR/\$f" >/dev/null || { echo "WRITE_FAIL \$f"; pm install-abandon "\$SID" >/dev/null 2>&1; exit 93; }
done
echo ">> commit"
pm install-commit "\$SID" || { echo "COMMIT_FAIL"; exit 94; }
rm -rf "\$DIR"
echo "INSTALL_OK"
EOF

# 5. Task per device
run_one() {
    local serial="$1"
    local out
    out="$(adb -s "$serial" shell "$REMOTE" 2>&1)"
    if echo "$out" | grep -q "INSTALL_OK"; then
        ok "$serial -> Install OK"
        return 0
    else
        err "$serial -> Gagal"
        echo "$out" | grep -qE "NO_DOWNLOADER" && warn "  Device tak punya curl/wget. Pakai script host (install_multiapk.sh)."
        echo "$out" | grep -qE "DL_FAIL"       && warn "  Gagal download dari GitHub (cek internet device / URL)."
        echo "$out" | grep -qE "COMMIT_FAIL"   && warn "  Commit gagal (signature/versi bentrok? coba -r)."
        echo "$out" | tail -n 8 | sed 's/^/    /'
        return 1
    fi
}
export -f run_one ok err warn
export REMOTE

# 6. Jalankan
if [[ $PARALLEL -eq 1 && ${#TARGETS[@]} -gt 1 ]]; then
    info "Menjalankan paralel (maks $MAX_PAR device)..."
    running=0
    for d in "${TARGETS[@]}"; do
        run_one "$d" &
        running=$((running+1))
        if [[ $running -ge $MAX_PAR ]]; then wait -n || true; running=$((running-1)); fi
    done
    wait
else
    for d in "${TARGETS[@]}"; do run_one "$d" || true; done
fi

echo "======================================="
echo "Selesai. Device diproses: ${#TARGETS[@]}"
