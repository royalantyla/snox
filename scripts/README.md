# Auto-install Multi-APK ke Banyak Device

Script untuk **install split-APK (multi-apk) dari GitHub ke banyak device** via ADB.
Ada **dua pendekatan**, pilih sesuai kebutuhan:

| Script | Siapa yang download | Metode install | Butuh curl/wget di device? |
|--------|--------------------|----------------|----------------------------|
| **Opsi A** `install_multiapk.*` | **Host** download sekali, lalu stream ke tiap device | `adb install-multiple` | Tidak |
| **Opsi B** `device_download_install.*` | **Tiap device** download sendiri dari GitHub | `pm install-create/write/commit` | Ya |

File:
- **`install_multiapk.py`** — **versi Python (rekomendasi)**, lintas OS, mencakup KEDUA mode dalam satu file.
- `install_multiapk.ps1` / `.sh` — **Opsi A** (host download).
- `device_download_install.ps1` / `.sh` — **Opsi B** (device download sendiri + menu pilih device).
- `devices.txt` — daftar device network (opsional).

---

## Versi Python (rekomendasi) — `install_multiapk.py`

Satu script untuk semua: mencakup kedua mode + menu pilih device, jalan di Windows/Linux/macOS/Termux
(butuh `python3` dan `adb`). Tidak perlu dependency eksternal (pakai `urllib` bawaan).

```bash
# Mode device (default): tiap device download sendiri, menu pilih device
python install_multiapk.py

# Semua device, reinstall (keep data)
python install_multiapk.py --devices all -r

# Hanya device tertentu
python install_multiapk.py --devices "192.168.1.50:5555,emulator-5554"

# Mode host: host download sekali lalu adb install-multiple ke tiap device
python install_multiapk.py --mode host --devices all

# Connect network dulu dari devices.txt, lalu menu pilih
python install_multiapk.py --devices-file devices.txt

# Serial (satu per satu) atau atur paralel
python install_multiapk.py -s
python install_multiapk.py -j 4
```

Opsi lengkap: `python install_multiapk.py --help`.

| Opsi | Fungsi |
|------|--------|
| `--mode device\|host` | `device` (default) tiap device download sendiri; `host` host download lalu install-multiple |
| `--devices all\|"s1,s2"` | pilih device tanpa menu |
| `--devices-file FILE` | connect device network (IP:PORT per baris) dulu |
| `-r, --reinstall` | reinstall / keep data |
| `-j, --jobs N` | maks install paralel (default 8) |
| `-s, --serial-mode` | jalankan satu per satu |
| `--force-download` | [mode host] paksa download ulang |

---

## Opsi A — Host download, lalu install ke semua device

`adb install-multiple` membaca file APK dari **komputer host**, lalu men-stream-nya ke device.
Jadi device **tidak perlu** punya `curl`/`wget` dan **tidak perlu root**. Alurnya:

1. Host download semua APK dari GitHub (`raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks`) ke folder `apk_cache/`.
2. Deteksi semua device online (`adb devices`).
3. Untuk tiap device jalankan `adb install-multiple nox.apk split_config.*.apk`.
4. Install dijalankan paralel supaya banyak device cepat selesai.

## Prasyarat

- **ADB (Android Platform Tools)** terpasang dan ada di PATH.
- Device sudah mengaktifkan **USB debugging** (atau **wireless debugging** untuk koneksi network).
- Pertama kali connect, terima prompt "Allow USB debugging" di layar tiap device.

## Pemakaian — Windows (PowerShell)

```powershell
# Install ke semua device yang sudah online
.\scripts\install_multiapk.ps1

# Connect ke device network dari devices.txt lalu reinstall (keep data)
.\scripts\install_multiapk.ps1 -DevicesFile .\scripts\devices.txt -Reinstall

# Paksa download ulang APK, batasi 4 install paralel
.\scripts\install_multiapk.ps1 -ForceDownload -MaxParallel 4

# Mode serial (satu per satu)
.\scripts\install_multiapk.ps1 -Parallel:$false
```

## Pemakaian — Linux / macOS / Termux (Bash)

```bash
chmod +x scripts/install_multiapk.sh

# Install ke semua device online
./scripts/install_multiapk.sh

# Connect dari devices.txt lalu reinstall
./scripts/install_multiapk.sh -f scripts/devices.txt -r

# Paksa download ulang, maks 4 paralel
./scripts/install_multiapk.sh -F -j 4

# Mode serial
./scripts/install_multiapk.sh -s
```

---

## Opsi B — Tiap device download sendiri + pilih device

Cocok kalau kamu ingin **tiap device menarik APK langsung dari GitHub** (host tidak perlu simpan file),
dan bisa **memilih device mana** yang menjalankan task.

Alurnya, untuk tiap device terpilih (via `adb shell`):
1. `curl`/`wget` di device download semua APK dari GitHub ke `/data/local/tmp`.
2. `pm install-create` → buat session.
3. `pm install-write` tiap apk (base + split) ke session.
4. `pm install-commit` → aplikasi terpasang.
5. File sementara dihapus.

> Device **harus** punya `curl` (Android 7+ / `/system/bin/curl`) atau `toybox wget`. Tidak butuh root.
> Kalau device tidak punya downloader, script kasih pesan jelas dan sarankan pakai Opsi A.

### Pemilihan device
- **Menu interaktif** (default): jalankan tanpa `-Devices`/`-d`, muncul daftar bernomor. Ketik `all`, atau nomor `1,3`, atau serial device.
- **Non-interaktif**: pakai `-Devices`/`-d` dengan `all` atau daftar serial dipisah koma.

### Windows (PowerShell)

```powershell
# Menu interaktif: pilih device saat diminta
.\scripts\device_download_install.ps1

# Semua device, reinstall, tanpa menu
.\scripts\device_download_install.ps1 -Devices all -Reinstall

# Hanya device tertentu
.\scripts\device_download_install.ps1 -Devices "192.168.1.50:5555,emulator-5554"

# Connect network dulu dari devices.txt, lalu menu
.\scripts\device_download_install.ps1 -DevicesFile .\scripts\devices.txt
```

### Linux / macOS / Termux (Bash)

```bash
chmod +x scripts/device_download_install.sh

# Menu interaktif
./scripts/device_download_install.sh

# Semua device, reinstall
./scripts/device_download_install.sh -d all -r

# Hanya device tertentu
./scripts/device_download_install.sh -d "192.168.1.50:5555,emulator-5554"

# Connect dari devices.txt lalu menu
./scripts/device_download_install.sh -f scripts/devices.txt
```

---

## Menghubungkan banyak device via WiFi (ADB TCP)

Sekali per device (butuh USB pertama kali):

```bash
adb -s <serial-usb> tcpip 5555
adb connect <ip-device>:5555
```

Lalu masukkan `IP:5555` tiap device ke `devices.txt`, dan jalankan script dengan opsi `-DevicesFile`/`-f`.

## Catatan

- Urutan APK di script: `nox.apk` (base) **harus pertama**, sisanya split config.
- Bila update APK di GitHub, jalankan dengan `-ForceDownload` / `-F` agar cache di-refresh.
- Flag reinstall (`-r`) mempertahankan data aplikasi; tanpa itu install akan gagal jika versi sudah terpasang dengan signature berbeda.
