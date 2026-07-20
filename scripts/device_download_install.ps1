<#
.SYNOPSIS
    Tiap DEVICE download split-APK sendiri dari GitHub, lalu install lewat pm session.
    Bisa pilih SEMUA device atau device tertentu.

.DESCRIPTION
    Alur kerja (Opsi B - device download sendiri):
      1. Host deteksi semua device online (adb devices).
      2. User memilih device: 'all' atau nomor/serial tertentu.
      3. Untuk tiap device terpilih (via adb shell):
           a. curl / wget di device download semua APK dari GitHub ke /data/local/tmp.
           b. Buat install session: pm install-create.
           c. pm install-write tiap apk (base + split) ke session.
           d. pm install-commit -> aplikasi terpasang.
           e. Bersihkan file sementara di device.
      4. Bisa jalan paralel supaya banyak device cepat selesai.

    Device HARUS punya curl (Android 7+ / /system/bin/curl) atau toybox wget.
    Tidak butuh root.

.PARAMETER Devices
    Pilih device tanpa menu interaktif. Isi 'all' atau daftar serial dipisah koma.
    Contoh: -Devices "all"  atau  -Devices "emulator-5554,192.168.1.50:5555"

.PARAMETER DevicesFile
    (Opsional) File berisi IP:PORT device network (satu per baris) untuk adb connect.

.PARAMETER Reinstall
    Pakai flag -r (reinstall / keep data) pada pm install-create.

.PARAMETER Parallel
    Install ke banyak device paralel. Default aktif.

.PARAMETER MaxParallel
    Batas install paralel. Default 8.

.EXAMPLE
    .\device_download_install.ps1
    Tampilkan menu, pilih device, lalu tiap device download & install sendiri.

.EXAMPLE
    .\device_download_install.ps1 -Devices all -Reinstall
    Semua device download sendiri lalu reinstall, tanpa menu.

.EXAMPLE
    .\device_download_install.ps1 -Devices "192.168.1.50:5555,192.168.1.51:5555"
    Hanya dua device itu yang menjalankan task.
#>

[CmdletBinding()]
param(
    [string]$Devices,
    [string]$DevicesFile,
    [switch]$Reinstall,
    [switch]$Parallel = $true,
    [int]$MaxParallel = 8
)

$ErrorActionPreference = 'Stop'

# ============================================================
# KONFIGURASI
# ============================================================
$RawBase = 'https://raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks'

# base apk HARUS pertama, sisanya split config.
$ApkFiles = @(
    'nox.apk',
    'split_config.en.apk',
    'split_config.in.apk',
    'split_config.ms.apk',
    'split_config.x86_64.apk',
    'split_config.xxhdpi.apk'
)

$RemoteDir = '/data/local/tmp/noxcat_apks'
# ============================================================

function Write-Info ($m) { Write-Host "[INFO ] $m" -ForegroundColor Cyan }
function Write-Ok   ($m) { Write-Host "[ OK  ] $m" -ForegroundColor Green }
function Write-Warn ($m) { Write-Host "[WARN ] $m" -ForegroundColor Yellow }
function Write-Err  ($m) { Write-Host "[FAIL ] $m" -ForegroundColor Red }

if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
    Write-Err "adb tidak ditemukan di PATH. Install Android Platform Tools dulu."
    exit 1
}

# --- 1. Connect device network (opsional) ------------------
if ($DevicesFile) {
    if (-not (Test-Path $DevicesFile)) { Write-Err "DevicesFile '$DevicesFile' tidak ditemukan."; exit 1 }
    Write-Info "Menghubungkan device dari $DevicesFile ..."
    Get-Content $DevicesFile |
        Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') } |
        ForEach-Object { adb connect $_.Trim() | Out-Null }
    Start-Sleep -Seconds 2
}

# --- 2. Ambil daftar device online -------------------------
$allDevices = adb devices |
    Select-Object -Skip 1 |
    Where-Object { $_ -match '\tdevice$' } |
    ForEach-Object { ($_ -split '\t')[0] }

if (-not $allDevices -or $allDevices.Count -eq 0) {
    Write-Err "Tidak ada device online. Cek 'adb devices'."
    exit 1
}

# --- 3. Pilih device ---------------------------------------
function Select-Devices {
    param([string[]]$Available, [string]$Preset)

    # Preset dari parameter (non-interaktif)
    if ($Preset) {
        if ($Preset.Trim().ToLower() -eq 'all') { return $Available }
        $wanted = $Preset -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        $chosen = $wanted | Where-Object { $Available -contains $_ }
        $missing = $wanted | Where-Object { $Available -notcontains $_ }
        if ($missing) { Write-Warn "Diabaikan (tidak online): $($missing -join ', ')" }
        return $chosen
    }

    # Menu interaktif
    Write-Host "`nDevice online:" -ForegroundColor White
    for ($i = 0; $i -lt $Available.Count; $i++) {
        Write-Host ("  [{0}] {1}" -f ($i + 1), $Available[$i])
    }
    Write-Host "  [all] Semua device" -ForegroundColor White
    $answer = Read-Host "`nPilih device (contoh: 'all' atau '1,3' atau serial)"

    if ($answer.Trim().ToLower() -eq 'all' -or $answer.Trim() -eq '') { return $Available }

    $chosen = @()
    foreach ($tok in ($answer -split ',')) {
        $t = $tok.Trim()
        if ($t -match '^\d+$') {
            $idx = [int]$t - 1
            if ($idx -ge 0 -and $idx -lt $Available.Count) { $chosen += $Available[$idx] }
            else { Write-Warn "Nomor di luar jangkauan: $t" }
        } elseif ($Available -contains $t) {
            $chosen += $t
        } else {
            Write-Warn "Bukan nomor/serial valid: $t"
        }
    }
    return ($chosen | Select-Object -Unique)
}

$targets = Select-Devices -Available $allDevices -Preset $Devices
if (-not $targets -or $targets.Count -eq 0) {
    Write-Err "Tidak ada device terpilih. Batal."
    exit 1
}
Write-Ok "$($targets.Count) device dipilih: $($targets -join ', ')"

# --- 4. Bangun remote shell script (dijalankan DI device) --
$reinstallFlag = if ($Reinstall) { '-r' } else { '' }
$fileListSh = ($ApkFiles -join ' ')

# Script ini dijalankan lewat `adb shell`. Device yang download & install.
$remoteScript = @"
set -e
DIR="$RemoteDir"
BASE="$RawBase"
FILES="$fileListSh"
rm -rf "`$DIR"; mkdir -p "`$DIR"

# Pilih downloader yang tersedia di device
if command -v curl >/dev/null 2>&1; then DL="curl -L -sS -o"; 
elif [ -x /system/bin/curl ]; then DL="/system/bin/curl -L -sS -o";
elif command -v wget >/dev/null 2>&1; then DL="wget -O"; 
elif command -v toybox >/dev/null 2>&1; then DL="toybox wget -O";
else echo "NO_DOWNLOADER"; exit 90; fi

echo ">> Downloader: `$DL"
for f in `$FILES; do
  echo ">> download `$f"
  `$DL "`$DIR/`$f" "`$BASE/`$f" || { echo "DL_FAIL `$f"; exit 91; }
done

# Buat install session
SID=`$(pm install-create $reinstallFlag 2>/dev/null | tr -dc '0-9')
if [ -z "`$SID" ]; then echo "SESSION_FAIL"; exit 92; fi
echo ">> session `$SID"

for f in `$FILES; do
  SZ=`$(wc -c < "`$DIR/`$f" | tr -d ' ')
  echo ">> write `$f (`$SZ bytes)"
  pm install-write -S "`$SZ" "`$SID" "`$f" "`$DIR/`$f" >/dev/null || { echo "WRITE_FAIL `$f"; pm install-abandon "`$SID" >/dev/null 2>&1; exit 93; }
done

echo ">> commit"
pm install-commit "`$SID" || { echo "COMMIT_FAIL"; exit 94; }

rm -rf "`$DIR"
echo "INSTALL_OK"
"@

# --- 5. Fungsi task per device -----------------------------
$scriptBlock = {
    param($serial, $remoteScript)
    $out = & adb -s $serial shell $remoteScript 2>&1 | Out-String
    [pscustomobject]@{
        Serial  = $serial
        Success = ($out -match 'INSTALL_OK')
        Output  = $out.Trim()
    }
}

# --- 6. Jalankan -------------------------------------------
$results = @()
if ($Parallel -and $targets.Count -gt 1) {
    Write-Info "Menjalankan paralel (maks $MaxParallel device)..."
    $jobs = @()
    foreach ($d in $targets) {
        while (@($jobs | Where-Object { $_.State -eq 'Running' }).Count -ge $MaxParallel) {
            Start-Sleep -Milliseconds 300
        }
        $jobs += Start-Job -ScriptBlock $scriptBlock -ArgumentList $d, $remoteScript
    }
    $results = $jobs | Wait-Job | Receive-Job
    $jobs | Remove-Job -Force
} else {
    foreach ($d in $targets) {
        Write-Info "Task di $d ..."
        $results += & $scriptBlock $d $remoteScript
    }
}

# --- 7. Laporan --------------------------------------------
Write-Host "`n================ HASIL ================" -ForegroundColor White
$okCount = 0
foreach ($r in $results) {
    if ($r.Success) {
        Write-Ok "$($r.Serial) -> Install OK"
        $okCount++
    } else {
        Write-Err "$($r.Serial) -> Gagal"
        # tampilkan kode error yang dikenal
        switch -Regex ($r.Output) {
            'NO_DOWNLOADER' { Write-Warn "  Device tidak punya curl/wget. Pakai script host (install_multiapk.ps1)." }
            'DL_FAIL'       { Write-Warn "  Gagal download dari GitHub (cek koneksi internet device / URL)." }
            'SESSION_FAIL'  { Write-Warn "  Gagal buat install session (pm install-create)." }
            'WRITE_FAIL'    { Write-Warn "  Gagal menulis apk ke session." }
            'COMMIT_FAIL'   { Write-Warn "  Commit gagal (signature/versi bentrok? coba -Reinstall)." }
        }
        Write-Host ($r.Output -split "`n" | Select-Object -Last 8 | Out-String) -ForegroundColor DarkGray
    }
}
Write-Host "=======================================" -ForegroundColor White
Write-Host "Berhasil: $okCount / $($results.Count) device" -ForegroundColor $(if ($okCount -eq $results.Count) { 'Green' } else { 'Yellow' })

if ($okCount -ne $results.Count) { exit 2 }
