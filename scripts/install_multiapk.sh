#!/usr/bin/env bash
# ============================================================
# install_multiapk.sh
# Download split-APK (multi-apk) dari GitHub lalu auto-install
# ke SEMUA device online via ADB.
#
# Alur (Opsi A - direkomendasikan):
#   1. Host download semua APK dari GitHub raw ke cache lokal.
#   2. Deteksi semua device online (adb devices).
#   3. Tiap device: adb install-multiple (base + semua split).
#   4. Install paralel supaya banyak device cepat selesai.
#
# Pemakaian:
#   ./install_multiapk.sh                     # install ke semua device online
#   ./install_multiapk.sh -f devices.txt -r   # connect dulu, lalu reinstall
#
# Opsi:
#   -f FILE   file berisi IP:PORT device network (satu per baris) untuk adb connect
#   -r        reinstall (flag -r, keep data)
#   -F        paksa download ulang APK
#   -j N      maks install paralel (default 8)
#   -s        mode serial (tanpa paralel)
# ============================================================
set -euo pipefail

# ---------------- KONFIGURASI ----------------
RAW_BASE="https://raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks"

# base apk HARUS pertama
APK_FILES=(
    "nox.apk"
    "split_config.en.apk"
    "split_config.in.apk"
    "split_config.ms.apk"
    "split_config.x86_64.apk"
    "split_config.xxhdpi.apk"
)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="$SCRIPT_DIR/apk_cache"
# ---------------------------------------------

DEVICES_FILE=""
REINSTALL=""
FORCE=0
MAX_PAR=8
PARALLEL=1

while getopts "f:rFj:s" opt; do
    case "$opt" in
        f) DEVICES_FILE="$OPTARG" ;;
        r) REINSTALL="-r" ;;
        F) FORCE=1 ;;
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
        info "adb connect $line"
        adb connect "$line" >/dev/null || true
    done < "$DEVICES_FILE"
    sleep 2
fi

# 2. Download APK
mkdir -p "$CACHE_DIR"
LOCAL_PATHS=()
DL_CMD=""
if command -v curl >/dev/null 2>&1; then DL_CMD="curl";
elif command -v wget >/dev/null 2>&1; then DL_CMD="wget";
else err "Butuh curl atau wget."; exit 1; fi

for f in "${APK_FILES[@]}"; do
    dest="$CACHE_DIR/$f"
    url="$RAW_BASE/$f"
    [[ $FORCE -eq 1 && -f "$dest" ]] && rm -f "$dest"
    if [[ -f "$dest" ]]; then
        info "Cache hit: $f"
    else
        info "Download: $url"
        if [[ "$DL_CMD" == "curl" ]]; then
            curl -fsSL "$url" -o "$dest" || { err "Gagal download $f"; exit 1; }
        else
            wget -q "$url" -O "$dest" || { err "Gagal download $f"; exit 1; }
        fi
        ok "Tersimpan: $f"
    fi
    LOCAL_PATHS+=("$dest")
done

# 3. Daftar device online
mapfile -t DEVICES < <(adb devices | awk 'NR>1 && $2=="device" {print $1}')
[[ ${#DEVICES[@]} -eq 0 ]] && { err "Tidak ada device online."; exit 1; }
ok "${#DEVICES[@]} device online: ${DEVICES[*]}"

# 4. Fungsi install satu device
install_one() {
    local serial="$1"; shift
    local logf; logf="$(mktemp)"
    if adb -s "$serial" install-multiple $REINSTALL "$@" >"$logf" 2>&1 \
        && ! grep -qi "Failure" "$logf"; then
        ok "$serial -> Success"
        rm -f "$logf"
        return 0
    else
        err "$serial -> Gagal"
        sed 's/^/    /' "$logf"
        rm -f "$logf"
        return 1
    fi
}
export -f install_one ok err
export REINSTALL

# 5. Jalankan
FAIL=0
if [[ $PARALLEL -eq 1 ]]; then
    info "Install paralel (maks $MAX_PAR device)..."
    running=0
    for d in "${DEVICES[@]}"; do
        install_one "$d" "${LOCAL_PATHS[@]}" &
        running=$((running+1))
        if [[ $running -ge $MAX_PAR ]]; then wait -n || true; running=$((running-1)); fi
    done
    wait
else
    for d in "${DEVICES[@]}"; do
        install_one "$d" "${LOCAL_PATHS[@]}" || FAIL=$((FAIL+1))
    done
fi

echo "======================================="
echo "Selesai. Total device: ${#DEVICES[@]}"
