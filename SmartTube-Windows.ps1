<#
.SYNOPSIS
  One-click SmartTube on Windows via the official Android emulator.

.DESCRIPTION
  1. Installs Android command-line tools, emulator, platform-tools, build-tools
     and an x86_64 system image into %LOCALAPPDATA%\SmartTubeAndroid (no Android Studio needed).
  2. Downloads the official x86 SmartTube APK from the same GitHub manifest the app itself
     uses for self-updates (or uses -ApkPath).
  3. Verifies the APK signing certificate against the pinned SmartTube certificate.
  4. Creates a TV-profile AVD, boots it, installs and launches SmartTube.
  5. Writes Launch-SmartTube.cmd next to this script for next time.

  Safe to re-run: finished steps are skipped.

.PARAMETER Channel     beta (default) or stable
.PARAMETER ApkPath     Use a local APK instead of downloading (must match the emulator ABI,
                       see notes: the arm64-only APK needs an ARM-translating image, API 30+).
.PARAMETER ImageKind   tv (Android TV image, default) or phone (Google APIs image)
.PARAMETER ApiLevel    Android API level for the system image (default 34)
.PARAMETER RamMB       Emulator RAM (default 3072)
.PARAMETER SkipSignatureCheck  Skip the certificate pin check (not recommended)
.PARAMETER LaunchOnly  Just boot the existing AVD and start the app

.NOTES
  Requires: Windows 10/11 64-bit, CPU virtualization enabled in BIOS/UEFI, and the
  "Windows Hypervisor Platform" optional feature (for hardware acceleration).
  Run in a normal (non-admin) PowerShell:  powershell -ExecutionPolicy Bypass -File .\SmartTube-Windows.ps1
#>
[CmdletBinding()]
param(
    [ValidateSet('beta','stable')][string]$Channel = 'beta',
    [string]$ApkPath,
    [ValidateSet('tv','phone')][string]$ImageKind = 'tv',
    [int]$ApiLevel = 34,
    [int]$RamMB = 3072,
    [switch]$SkipSignatureCheck,
    [switch]$LaunchOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # much faster Invoke-WebRequest

# --- constants (derived from the analyzed APK) --------------------------------------------
# SHA-256 of the SmartTube signing certificate found in SmartTube_beta_32_83_arm64-v8a.apk
$PinnedCertSha256 = '109735aa24fe85e2e1623ebb3b1ecc4bf4263f4c6374e4411d646bfa2eda482a'
# Update manifest baked into the app's resources (res: update_urls)
$BetaManifestUrl  = 'https://github.com/yuliskov/SmartTubeNext/releases/download/latest/smarttube_beta2.json'
# Stable x86 URL baked into StableRestorePresenter
$StableX86Url     = 'https://github.com/yuliskov/SmartTube/releases/download/latest/smarttube_stable_x86.apk'
$CmdlineToolsUrl  = 'https://dl.google.com/android/repository/commandlinetools-win-11076708_latest.zip'

$Root    = Join-Path $env:LOCALAPPDATA 'SmartTubeAndroid'
$Sdk     = Join-Path $Root 'sdk'
$Cache   = Join-Path $Root 'cache'
$AvdName = 'SmartTube'
$env:ANDROID_HOME     = $Sdk
$env:ANDROID_SDK_ROOT = $Sdk

$SdkManager = Join-Path $Sdk 'cmdline-tools\latest\bin\sdkmanager.bat'
$AvdManager = Join-Path $Sdk 'cmdline-tools\latest\bin\avdmanager.bat'
$Adb        = Join-Path $Sdk 'platform-tools\adb.exe'
$Emulator   = Join-Path $Sdk 'emulator\emulator.exe'
$BuildTools = '34.0.0'

function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

function Get-Image {
    if ($ImageKind -eq 'tv') { return "system-images;android-$ApiLevel;android-tv;x86" }
    return "system-images;android-$ApiLevel;google_apis;x86_64"
}

function Wait-Boot {
    Info 'Waiting for the emulator to finish booting (first boot can take several minutes)...'
    & $Adb wait-for-device | Out-Null
    for ($i = 0; $i -lt 300; $i++) {
        $b = (& $Adb shell getprop sys.boot_completed 2>$null) -join ''
        if ($b.Trim() -eq '1') { Ok 'Emulator booted.'; return }
        Start-Sleep -Seconds 2
    }
    Die 'Emulator did not finish booting in 10 minutes.'
}

function Start-Emu {
    $running = (& $Adb devices 2>$null) -match 'emulator-\d+\s+device'
    if ($running) { Ok 'Emulator already running.'; return }
    Info "Starting emulator '$AvdName'..."
    $emuArgs = @('-avd', $AvdName, '-no-boot-anim', '-gpu', 'auto', '-netdelay', 'none', '-netspeed', 'full')
    Start-Process -FilePath $Emulator -ArgumentList $emuArgs -WindowStyle Normal | Out-Null
    Start-Sleep -Seconds 5
    Wait-Boot
}

function Get-PackageName([string]$apk) {
    $aapt2 = Join-Path $Sdk "build-tools\$BuildTools\aapt2.exe"
    if (Test-Path $aapt2) {
        $out = (& $aapt2 dump packagename $apk 2>$null) -join ''
        if ($out.Trim()) { return $out.Trim() }
    }
    return 'org.smarttube.beta'
}

function Start-App([string]$pkg) {
    Info "Launching $pkg ..."
    & $Adb shell monkey -p $pkg -c android.intent.category.LEANBACK_LAUNCHER 1 2>$null | Out-Null
    & $Adb shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>$null | Out-Null
}

# --- launch-only fast path ----------------------------------------------------------------
if ($LaunchOnly) {
    if (-not (Test-Path $Emulator)) { Die 'Nothing installed yet. Run without -LaunchOnly first.' }
    Start-Emu
    $pkgFile = Join-Path $Root 'package.txt'
    $pkg = if (Test-Path $pkgFile) { (Get-Content $pkgFile -Raw).Trim() } else { 'org.smarttube.beta' }
    Start-App $pkg
    exit 0
}

# --- preflight ----------------------------------------------------------------------------
if (-not [Environment]::Is64BitOperatingSystem) { Die 'A 64-bit Windows is required.' }

$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
if ($cpu -and $cpu.VirtualizationFirmwareEnabled -eq $false) {
    Warn 'CPU virtualization looks disabled. Enable VT-x / AMD-V (SVM) in BIOS/UEFI or the emulator will be extremely slow or refuse to start.'
}
try {
    $feat = Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -ErrorAction Stop
    if ($feat.State -ne 'Enabled') {
        Warn 'Windows Hypervisor Platform is not enabled. Run (as admin) and reboot:'
        Warn '  Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All'
    }
} catch {
    Warn 'Could not check the Windows Hypervisor Platform feature (needs admin). Continuing; the emulator will tell you if acceleration is missing.'
}

New-Item -ItemType Directory -Force -Path $Root, $Sdk, $Cache | Out-Null

# --- Java ---------------------------------------------------------------------------------
if (-not (Get-Command java -ErrorAction SilentlyContinue)) {
    Info 'Java not found. Installing Microsoft OpenJDK 17 via winget...'
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Die 'winget not available. Install a JDK 17+ manually (https://learn.microsoft.com/java/openjdk/download) and re-run.'
    }
    winget install --id Microsoft.OpenJDK.17 -e --accept-package-agreements --accept-source-agreements | Out-Null
    $jdk = Get-ChildItem 'C:\Program Files\Microsoft\jdk-17*' -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($jdk) { $env:JAVA_HOME = $jdk.FullName; $env:Path = "$($jdk.FullName)\bin;$env:Path" }
    if (-not (Get-Command java -ErrorAction SilentlyContinue)) { Die 'Java was installed but is not on PATH yet. Open a new PowerShell window and re-run.' }
}
Ok 'Java OK.'

# --- Android SDK command-line tools -------------------------------------------------------
if (-not (Test-Path $SdkManager)) {
    Info 'Downloading Android command-line tools...'
    $zip = Join-Path $Cache 'cmdline-tools.zip'
    Invoke-WebRequest -Uri $CmdlineToolsUrl -OutFile $zip -UseBasicParsing
    $tmp = Join-Path $Cache 'cmdline-extract'
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $dest = Join-Path $Sdk 'cmdline-tools\latest'
    New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    Move-Item (Join-Path $tmp 'cmdline-tools') $dest
}
Ok 'Command-line tools present.'

Info 'Accepting SDK licenses...'
(1..30 | ForEach-Object { 'y' }) | & $SdkManager --sdk_root=$Sdk --licenses | Out-Null

# --- SDK packages -------------------------------------------------------------------------
$image = Get-Image
Info 'Installing SDK packages (platform-tools, emulator, build-tools, system image). This is a large download...'
& $SdkManager --sdk_root=$Sdk 'platform-tools' 'emulator' "build-tools;$BuildTools"
if ($LASTEXITCODE -ne 0) { Die 'sdkmanager failed for base packages.' }

& $SdkManager --sdk_root=$Sdk $image
if ($LASTEXITCODE -ne 0) {
    if ($ImageKind -eq 'tv') {
        Warn "TV image '$image' unavailable. Falling back to the phone/tablet Google APIs image."
        $ImageKind = 'phone'
        $image = Get-Image
        & $SdkManager --sdk_root=$Sdk $image
        if ($LASTEXITCODE -ne 0) { Die "sdkmanager failed for $image." }
    } else { Die "sdkmanager failed for $image." }
}
Ok "System image: $image"

# --- APK ----------------------------------------------------------------------------------
if ($ApkPath) {
    if (-not (Test-Path $ApkPath)) { Die "APK not found: $ApkPath" }
    $apk = (Resolve-Path $ApkPath).Path
    Warn 'Using a local APK. If it is arm64-only, the emulator needs ARM translation (API 30+ x86_64 images; the TV x86 image may not have it).'
} else {
    $apk = Join-Path $Cache "smarttube_${Channel}_x86.apk"
    if ($Channel -eq 'beta') {
        Info 'Reading the official beta manifest (same one the app uses to self-update)...'
        $manifest = Invoke-RestMethod -Uri $BetaManifestUrl -UseBasicParsing
        $url = @($manifest.package.'downloadUrlList_x86')[0]
        if (-not $url) { Die 'x86 URL missing from the manifest.' }
    } else {
        $url = $StableX86Url
    }
    Info "Downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $apk -UseBasicParsing
}
Ok "APK: $apk"

# --- signature verification ---------------------------------------------------------------
if (-not $SkipSignatureCheck) {
    $apksigner = Join-Path $Sdk "build-tools\$BuildTools\apksigner.bat"
    $certOut = (& $apksigner verify --print-certs $apk 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { Die "apksigner could not verify the APK:`n$certOut" }
    $m = [regex]::Match($certOut, 'certificate SHA-256 digest:\s*([0-9a-fA-F]{64})')
    if (-not $m.Success) { Die "Could not read the certificate digest:`n$certOut" }
    if ($m.Groups[1].Value.ToLower() -ne $PinnedCertSha256) {
        Die "Signing certificate mismatch!`n  expected $PinnedCertSha256`n  got      $($m.Groups[1].Value)`nRefusing to install. (Use -SkipSignatureCheck only if you trust this file.)"
    }
    Ok 'Signature matches the pinned SmartTube certificate.'
} else {
    Warn 'Signature check skipped.'
}

$pkg = Get-PackageName $apk
Set-Content -Path (Join-Path $Root 'package.txt') -Value $pkg
Ok "Package: $pkg"

# --- AVD ----------------------------------------------------------------------------------
$existing = (& $AvdManager list avd 2>$null) -join "`n"
if ($existing -notmatch "Name:\s*$AvdName\b") {
    Info "Creating AVD '$AvdName'..."
    'no' | & $AvdManager create avd -n $AvdName -k $image -d tv_1080p --force | Out-Null
    if ($LASTEXITCODE -ne 0) { Die 'avdmanager could not create the AVD.' }

    $cfg = Join-Path $env:USERPROFILE ".android\avd\$AvdName.avd\config.ini"
    if (Test-Path $cfg) {
        $lines = [System.Collections.Generic.List[string]](Get-Content $cfg)
        function Set-Cfg([string]$k, [string]$v) {
            $idx = -1
            for ($n = 0; $n -lt $lines.Count; $n++) { if ($lines[$n] -like "$k=*") { $idx = $n; break } }
            if ($idx -ge 0) { $lines[$idx] = "$k=$v" } else { $lines.Add("$k=$v") }
        }
        Set-Cfg 'hw.keyboard'  'yes'
        Set-Cfg 'hw.ramSize'   "$RamMB"
        Set-Cfg 'hw.cpu.ncore' '4'
        Set-Cfg 'disk.dataPartition.size' '6G'
        Set-Content -Path $cfg -Value $lines
    }
    Ok 'AVD created.'
} else {
    Ok "AVD '$AvdName' already exists."
}

# --- boot, install, launch ----------------------------------------------------------------
& $Adb start-server | Out-Null
Start-Emu
Info 'Installing SmartTube...'
$res = (& $Adb install -r -g $apk 2>&1) -join "`n"
if ($res -notmatch 'Success') {
    if ($res -match 'INSTALL_FAILED_NO_MATCHING_ABIS') {
        Die "ABI mismatch: this APK has no native libraries for the emulator CPU. Use the default x86 download (omit -ApkPath) or an API 30+ x86_64 image with ARM translation (-ImageKind phone)."
    }
    Die "adb install failed:`n$res"
}
Ok 'Installed.'
Start-App $pkg

# --- helper launcher ----------------------------------------------------------------------
$launcher = Join-Path $PSScriptRoot 'Launch-SmartTube.cmd'
$self     = $MyInvocation.MyCommand.Path
if ($self) {
    Set-Content -Path $launcher -Encoding ASCII -Value "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"$self`" -LaunchOnly"
    Ok "Next time just double-click: $launcher"
}

Write-Host ''
Write-Host 'Controls: arrow keys = D-pad, Enter = select, Esc = Back.' -ForegroundColor White
Write-Host 'Sign in from SmartTube: Settings > Accounts, then open youtube.com/activate on any device and enter the code.' -ForegroundColor White
