<#
.SYNOPSIS
    Download split-APK (multi-apk) dari GitHub lalu auto-install ke SEMUA device online via ADB.

.DESCRIPTION
    Alur kerja (Opsi A - direkomendasikan):
      1. Host (komputer ini) download semua APK dari GitHub raw ke folder cache lokal.
      2. Deteksi semua device yang online (adb devices).
      3. Untuk tiap device jalankan `adb install-multiple` (base + semua split).
      4. Bisa jalan paralel supaya banyak device cepat selesai.

    `adb install-multiple` membaca APK dari komputer host lalu men-stream-nya ke device,
    jadi device TIDAK perlu punya curl/wget dan tidak perlu root.

.PARAMETER DevicesFile
    (Opsional) File teks berisi daftar IP:PORT device network (satu per baris) untuk `adb connect`.
    Contoh baris: 192.168.1.50:5555

.PARAMETER Parallel
    Install ke banyak device secara paralel. Default: aktif.

.PARAMETER MaxParallel
    Batas jumlah install paralel. Default 8.

.PARAMETER Reinstall
    Pakai flag -r (reinstall / keep data) saat install.

.PARAMETER ForceDownload
    Paksa download ulang APK walau sudah ada di cache.

.EXAMPLE
    .\install_multiapk.ps1
    Install ke semua device USB/network yang sudah online.

.EXAMPLE
    .\install_multiapk.ps1 -DevicesFile .\devices.txt -Reinstall
    Connect dulu ke device di devices.txt, lalu reinstall ke semua device.
#>

[CmdletBinding()]
param(
    [string]$DevicesFile,
    [switch]$Parallel = $true,
    [int]$MaxParallel = 8,
    [switch]$Reinstall,
    [switch]$ForceDownload
)

$ErrorActionPreference = 'Stop'

# ============================================================
# KONFIGURASI - sesuaikan bila repo / cabang / file berubah
# ============================================================
$RawBase = 'https://raw.githubusercontent.com/royalantyla/snox/main/noxcat_apks'

# base.apk HARUS pertama, sisanya split config.
$ApkFiles = @(
    'nox.apk',                    # base apk
    'split_config.en.apk',
    'split_config.in.apk',
    'split_config.ms.apk',
    'split_config.x86_64.apk',
    'split_config.xxhdpi.apk'
)

$CacheDir = Join-Path $PSScriptRoot 'apk_cache'
# ============================================================

function Write-Info  ($m) { Write-Host "[INFO ] $m" -ForegroundColor Cyan }
function Write-Ok    ($m) { Write-Host "[ OK  ] $m" -ForegroundColor Green }
function Write-Warn  ($m) { Write-Host "[WARN ] $m" -ForegroundColor Yellow }
function Write-Err   ($m) { Write-Host "[FAIL ] $m" -ForegroundColor Red }

# --- 0. Cek adb tersedia -----------------------------------
if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
    Write-Err "adb tidak ditemukan di PATH. Install Android Platform Tools dulu."
    exit 1
}

# --- 1. Connect device network (opsional) ------------------
if ($DevicesFile) {
    if (-not (Test-Path $DevicesFile)) {
        Write-Err "DevicesFile '$DevicesFile' tidak ditemukan."
        exit 1
    }
    Write-Info "Menghubungkan device dari $DevicesFile ..."
    Get-Content $DevicesFile |
        Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') } |
        ForEach-Object {
            $target = $_.Trim()
            Write-Info "adb connect $target"
            adb connect $target | Out-Null
        }
    Start-Sleep -Seconds 2
}

# --- 2. Download APK dari GitHub ---------------------------
if (-not (Test-Path $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir | Out-Null }

$localPaths = @()
foreach ($f in $ApkFiles) {
    $dest = Join-Path $CacheDir $f
    $url  = "$RawBase/$f"
    if ($ForceDownload -and (Test-Path $dest)) { Remove-Item $dest -Force }
    if (Test-Path $dest) {
        Write-Info "Cache hit: $f"
    } else {
        Write-Info "Download: $url"
        try {
            Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing
            Write-Ok "Tersimpan: $f ($([math]::Round((Get-Item $dest).Length/1MB,2)) MB)"
        } catch {
            Write-Err "Gagal download $f : $($_.Exception.Message)"
            exit 1
        }
    }
    $localPaths += $dest
}

# --- 3. Ambil daftar device online -------------------------
$devices = adb devices |
    Select-Object -Skip 1 |
    Where-Object { $_ -match '\tdevice$' } |
    ForEach-Object { ($_ -split '\t')[0] }

if (-not $devices -or $devices.Count -eq 0) {
    Write-Err "Tidak ada device online. Cek 'adb devices'."
    exit 1
}
Write-Ok "$($devices.Count) device online: $($devices -join ', ')"

# --- 4. Fungsi install untuk satu device -------------------
$installFlags = @('install-multiple')
if ($Reinstall) { $installFlags += '-r' }

$scriptBlock = {
    param($serial, $flags, $apks)
    $out = & adb -s $serial @flags @apks 2>&1
    [pscustomobject]@{
        Serial  = $serial
        Success = ($LASTEXITCODE -eq 0 -and $out -notmatch 'Failure')
        Output  = ($out | Out-String).Trim()
    }
}

# --- 5. Jalankan install -----------------------------------
$results = @()
if ($Parallel) {
    Write-Info "Install paralel (maks $MaxParallel device sekaligus)..."
    $jobs = @()
    foreach ($d in $devices) {
        while (@($jobs | Where-Object { $_.State -eq 'Running' }).Count -ge $MaxParallel) {
            Start-Sleep -Milliseconds 300
        }
        $jobs += Start-Job -ScriptBlock $scriptBlock -ArgumentList $d, $installFlags, $localPaths
    }
    $results = $jobs | Wait-Job | Receive-Job
    $jobs | Remove-Job -Force
} else {
    foreach ($d in $devices) {
        Write-Info "Install ke $d ..."
        $results += & $scriptBlock $d $installFlags $localPaths
    }
}

# --- 6. Laporan --------------------------------------------
Write-Host "`n================ HASIL ================" -ForegroundColor White
$okCount = 0
foreach ($r in $results) {
    if ($r.Success) {
        Write-Ok "$($r.Serial) -> Success"
        $okCount++
    } else {
        Write-Err "$($r.Serial) -> Gagal"
        Write-Host $r.Output -ForegroundColor DarkGray
    }
}
Write-Host "=======================================" -ForegroundColor White
Write-Host "Berhasil: $okCount / $($results.Count) device" -ForegroundColor $(if ($okCount -eq $results.Count) { 'Green' } else { 'Yellow' })

if ($okCount -ne $results.Count) { exit 2 }
