<#
.SYNOPSIS
    Builds a debug APK, installs it on a USB-debugging device, and launches it.

.DESCRIPTION
    - Locates a JDK (JAVA_HOME or common install locations) and an Android SDK
      (ANDROID_SDK_ROOT/ANDROID_HOME, the temp SDK used during development, or
      the standard per-user location), and writes local.properties if missing.
    - Builds :app:assembleFossDebug (use -Flavor gplay for the Play flavor).
    - Installs the APK with adb and launches MainActivity.

.PARAMETER Flavor
    Product flavor to build: foss (default) or gplay.

.PARAMETER Serial
    adb device serial to use when more than one device is connected.

.PARAMETER BuildOnly
    Build the APK only; do not touch adb/device.

.PARAMETER InstallOnly
    Skip the build and install the most recent debug APK for the flavor.

.PARAMETER NoLaunch
    Install the APK but do not launch the app.

.EXAMPLE
    Run the whole thing (build + install + launch) with no arguments:
        powershell -ExecutionPolicy Bypass -File .\build-debug.ps1

    Optional variants:
        powershell -ExecutionPolicy Bypass -File .\build-debug.ps1 -BuildOnly
        powershell -ExecutionPolicy Bypass -File .\build-debug.ps1 -Flavor gplay -Serial emulator-5554
#>
[CmdletBinding()]
param(
    [ValidateSet("foss", "gplay")]
    [string]$Flavor = "foss",
    [string]$Serial = "",
    [switch]$BuildOnly,
    [switch]$InstallOnly,
    [switch]$NoLaunch
)

# "Continue" (not "Stop") so Gradle/adb stderr output is shown normally instead of
# becoming terminating errors under Windows PowerShell 5.1; native exit codes are
# checked explicitly below.
$ErrorActionPreference = "Continue"
Set-Location $PSScriptRoot

function Test-Jdk([string]$Path) {
    return $Path -and (Test-Path (Join-Path $Path "bin\javac.exe")) -and (Test-Path (Join-Path $Path "bin\java.exe"))
}

function Test-Sdk([string]$Path) {
    return $Path -and (Test-Path (Join-Path $Path "platform-tools\adb.exe"))
}

function Fail([string]$Message) {
    Write-Host "`nERROR: $Message" -ForegroundColor Red
    exit 1
}

# --- 1. Locate a JDK -------------------------------------------------------
$jdkCandidates = @(
    $env:JAVA_HOME,
    "C:\Users\adith\AppData\Local\Temp\jdk21",
    "C:\Program Files\Android\Android Studio\jbr",
    "$env:LOCALAPPDATA\Programs\Android Studio\jbr"
)
$jdkCandidates += Get-ChildItem "C:\Program Files\Java", "C:\Program Files\Eclipse Adoptium" -Directory -ErrorAction SilentlyContinue |
    ForEach-Object { $_.FullName }
$jdkCandidates += Get-ChildItem "C:\Program Files\Microsoft" -Directory -Filter "jdk*" -ErrorAction SilentlyContinue |
    ForEach-Object { $_.FullName }

$javaHome = $jdkCandidates | Where-Object { Test-Jdk $_ } | Select-Object -First 1
if (-not $javaHome) {
    Fail "No JDK found. Install JDK 17 or newer (e.g. Temurin 21) or set JAVA_HOME to one."
}
$env:JAVA_HOME = $javaHome
Write-Host "JDK: $javaHome"

# --- 2. Locate the Android SDK ---------------------------------------------
$sdkCandidates = @(
    $env:ANDROID_SDK_ROOT,
    $env:ANDROID_HOME,
    "C:\Users\adith\AppData\Local\Temp\opencode\android-sdk",
    "$env:LOCALAPPDATA\Android\Sdk"
)
$sdkHome = $sdkCandidates | Where-Object { Test-Sdk $_ } | Select-Object -First 1
if (-not $sdkHome) {
    Fail "Android SDK not found. Install it with Android Studio or sdkmanager, or set ANDROID_SDK_ROOT."
}
$env:ANDROID_SDK_ROOT = $sdkHome
$env:ANDROID_HOME = $sdkHome
Write-Host "SDK: $sdkHome"

# local.properties is only needed when the SDK is not passed via env; create it
# once if absent (it is gitignored and never committed).
$localProps = Join-Path $PSScriptRoot "local.properties"
if (-not (Test-Path $localProps)) {
    # Java properties escaping (lint PropertyEscape): double backslashes, escape the drive colon.
    $escaped = $sdkHome.Replace('\', '\\').Replace(':', '\:')
    Set-Content -Path $localProps -Value "sdk.dir=$escaped" -Encoding ASCII
    Write-Host "Wrote local.properties -> $sdkHome"
}

# --- 3. Build ---------------------------------------------------------------
if (-not $InstallOnly) {
    Write-Host "`nBuilding debug APK ($Flavor flavor) ..."
    & .\gradlew.bat ":app:assemble${Flavor}Debug" --console=plain
    if ($LASTEXITCODE -ne 0) { Fail "Gradle build failed (exit code $LASTEXITCODE)." }
}

$apkDir = Join-Path $PSScriptRoot "app\build\outputs\apk\$Flavor\debug"
$apk = Get-ChildItem $apkDir -Filter "*.apk" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $apk) {
    Fail "No debug APK found in $apkDir. Run without -InstallOnly to build one first."
}
Write-Host "`nAPK: $($apk.FullName)"

if ($BuildOnly) {
    Write-Host "`nBuild-only mode: skipping adb install."
    exit 0
}

# --- 4. Find the device -----------------------------------------------------
$adb = Join-Path $sdkHome "platform-tools\adb.exe"
$adbArgs = @()
if ($Serial) {
    $adbArgs = @("-s", $Serial)
}

$deviceLines = & $adb @adbArgs devices
$authorized = @()
foreach ($line in ($deviceLines | Select-Object -Skip 1)) {
    $parts = $line -split '\s+'
    if ($parts.Count -ge 2 -and $parts[1] -eq "device") {
        $authorized += $parts[0]
    }
}

if ($authorized.Count -eq 0) {
    Fail "No authorized device found via adb. Connect your phone with USB debugging enabled and tap 'Allow' on the authorization prompt, then re-run this script. (adb devices output:`n$($deviceLines -join "`n"))"
}
if ($Serial -and $Serial -notin $authorized) {
    Fail "Device '$Serial' is not authorized/connected. Authorized devices: $($authorized -join ', ')"
}
if (-not $Serial) {
    $Serial = $authorized[0]
    if ($authorized.Count -gt 1) {
        Write-Host "Multiple devices connected; using '$Serial'. Pass -Serial to pick another." -ForegroundColor Yellow
    }
}
$adbArgs = @("-s", $Serial)
Write-Host "Device: $Serial"

# --- 5. Install and launch --------------------------------------------------
Write-Host "Installing $($apk.Name) ..."
& $adb @adbArgs install -r $apk.FullName
if ($LASTEXITCODE -ne 0) { Fail "adb install failed (exit code $LASTEXITCODE)." }

if ($NoLaunch) {
    Write-Host "`nInstalled. Skipping launch (-NoLaunch)."
    exit 0
}

# Debug builds use applicationIdSuffix ".debug" (see app/build.gradle.kts).
$packageName = "org.fossify.camera.debug"
$component = "$packageName/org.fossify.camera.activities.MainActivity"
Write-Host "Launching $component ..."
$launchOutput = & $adb @adbArgs shell am start -W -n $component
Write-Host ($launchOutput -join "`n")
if ($LASTEXITCODE -ne 0 -or ($launchOutput -match "Error")) {
    Fail "App install succeeded but launch via 'am start' failed. Open 'Camera' from the launcher manually."
}

Write-Host "`nDone. The camera app should now be open on your device." -ForegroundColor Green
