#requires -Version 5.1
<#
    Builds the education-edition (教育多媒体) Windows exe installer from this checkout.

    Prerequisites and the verification checklist are in README.md next to this script.
    Run it from a PowerShell prompt on Windows:

        powershell -ExecutionPolicy Bypass -File .\edu-build\build-edu.ps1

    The first run compiles vcpkg dependencies and the whole Rust crate, which takes
    30-60 minutes. Later runs reuse the caches.
#>
[CmdletBinding()]
param(
    [string]$VcpkgRoot = $env:VCPKG_ROOT,
    [string]$Triplet = 'x64-windows-static',
    [switch]$SkipCodegen,
    [switch]$SkipEnginePatch,
    [switch]$ApplyFlutterPatch
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Step([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Note([string]$Text) { Write-Host "    $Text" -ForegroundColor DarkGray }
function Fail([string]$Text) { Write-Host "ERROR: $Text" -ForegroundColor Red; exit 1 }
function Require([string]$Command, [string]$Hint) {
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { Fail "missing '$Command'. $Hint" }
}

if ($env:OS -ne 'Windows_NT') { Fail 'this script only builds the Windows installer' }

$repo = Split-Path -Parent $PSScriptRoot
Push-Location $repo
try {
    Step 'Toolchain'
    Require git 'Install Git for Windows.'
    Require cargo 'Install Rust 1.75 with the x86_64-pc-windows-msvc target.'
    Require rustc 'Install Rust 1.75 with the x86_64-pc-windows-msvc target.'
    Require flutter 'Install Flutter 3.24.5 and put it on PATH.'
    Require python 'Install Python 3 and put it on PATH.'

    $targets = (& rustup target list --installed) -join ' '
    if ($targets -notmatch 'x86_64-pc-windows-msvc') {
        Fail 'the x86_64-pc-windows-msvc target is missing: run rustup target add x86_64-pc-windows-msvc'
    }
    Note ((& rustc --version) -join ' ')
    Note ((& flutter --version) | Select-Object -First 1)

    Step 'Submodules'
    & git submodule update --init --recursive
    if ($LASTEXITCODE -ne 0) { Fail 'git submodule update failed' }

    Step 'vcpkg dependencies'
    if ([string]::IsNullOrWhiteSpace($VcpkgRoot)) {
        Fail 'VCPKG_ROOT is not set. Point it at a vcpkg checkout, e.g. setx VCPKG_ROOT C:\vcpkg'
    }
    $vcpkg = Join-Path $VcpkgRoot 'vcpkg.exe'
    if (-not (Test-Path $vcpkg)) { Fail "$vcpkg not found; bootstrap vcpkg first (bootstrap-vcpkg.bat)" }
    Note "triplet $Triplet (first run builds ffmpeg/libvpx/opus and can take a while)"
    & $vcpkg install --triplet $Triplet "--x-install-root=$VcpkgRoot\installed"
    if ($LASTEXITCODE -ne 0) { Fail 'vcpkg install failed' }

    Step 'Python requirements for the portable packer'
    & python -m pip install --disable-pip-version-check -r libs/portable/requirements.txt
    if ($LASTEXITCODE -ne 0) { Fail 'pip install failed' }

    Step 'Code generation tools'
    $installed = (& cargo install --list) -join "`n"
    if ($installed -notmatch 'cargo-expand') {
        Note 'installing cargo-expand 1.0.95'
        & cargo install cargo-expand --version 1.0.95 --locked
        if ($LASTEXITCODE -ne 0) { Fail 'cargo install cargo-expand failed' }
    }
    if ($installed -notmatch 'flutter_rust_bridge_codegen') {
        Note 'installing flutter_rust_bridge_codegen 1.80.1'
        & cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked
        if ($LASTEXITCODE -ne 0) { Fail 'cargo install flutter_rust_bridge_codegen failed' }
    }

    Step 'Flutter packages'
    Push-Location flutter
    try {
        & flutter pub get --enforce-lockfile
        if ($LASTEXITCODE -ne 0) { Fail 'flutter pub get failed; the committed pubspec.lock must match Flutter 3.24.5' }
    } finally { Pop-Location }

    $flutterRoot = Split-Path -Parent (Split-Path -Parent (Get-Command flutter).Source)

    if (-not $SkipEnginePatch) {
        Step 'RustDesk Flutter engine'
        $engineDir = Join-Path $flutterRoot 'bin\cache\artifacts\engine\windows-x64-release'
        if (-not (Test-Path $engineDir)) { Fail "$engineDir not found; run 'flutter precache --windows' first" }
        $zip = Join-Path $env:TEMP 'windows-x64-release.zip'
        $uri = 'https://github.com/rustdesk/engine/releases/download/main/windows-x64-release.zip'
        Note 'downloading the engine build the release pipeline uses'
        Invoke-WebRequest -Uri $uri -OutFile $zip -UseBasicParsing
        $expected = 'ec8cabf36ee4ff24c8d98de25b00e70781eb03876265aee84d0fe554a110036e'
        $actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
        if ($actual -ne $expected) { Fail "engine archive hash mismatch: $actual" }
        $expanded = Join-Path $env:TEMP 'windows-x64-release'
        if (Test-Path $expanded) { Remove-Item $expanded -Recurse -Force }
        Expand-Archive -Path $zip -DestinationPath $expanded -Force
        Copy-Item (Join-Path $expanded '*') $engineDir -Recurse -Force
    }

    if ($ApplyFlutterPatch) {
        Step 'Flutter dropdown patch'
        $patch = Join-Path $repo '.github\patches\flutter_3.24.4_dropdown_menu_enableFilter.diff'
        Push-Location $flutterRoot
        try {
            if (-not (Test-Path '.git')) {
                Note 'the Flutter SDK is not a git checkout, so the patch is skipped (only affects a dropdown filter glitch)'
            } else {
                & git apply $patch
                if ($LASTEXITCODE -ne 0) { Note 'patch already applied or does not apply; continuing' }
            }
        } finally { Pop-Location }
    }

    if (-not $SkipCodegen) {
        Step 'Flutter Rust bridge'
        Note 'the generated bridge files are not committed; the new FFI functions need this step'
        & flutter_rust_bridge_codegen --rust-input ./src/flutter_ffi.rs --dart-output ./flutter/lib/generated_bridge.dart --c-output ./flutter/macos/Runner/bridge_generated.h
        if ($LASTEXITCODE -ne 0) { Fail 'flutter_rust_bridge_codegen failed' }
        if (Test-Path 'flutter\ios\Runner') {
            Copy-Item 'flutter\macos\Runner\bridge_generated.h' 'flutter\ios\Runner\bridge_generated.h' -Force
        }
    }

    Step 'Building the app and the exe installer'
    Note 'without --skip-portable-pack, build.py packs rustdesk-<version>-install.exe'
    & python build.py --portable --flutter --hwcodec --vram
    if ($LASTEXITCODE -ne 0) { Fail 'build.py failed' }

    Step 'Renaming the installer'
    $installer = Get-ChildItem -Path $repo -Filter 'rustdesk-*-install.exe' | Select-Object -First 1
    if (-not $installer) { Fail 'the exe installer was not produced' }
    $version = ($installer.BaseName -replace '^rustdesk-', '') -replace '-install$', ''
    $target = Join-Path $repo "EduMedia-$version-install.exe"
    Move-Item -LiteralPath $installer.FullName -Destination $target -Force
    Write-Host "`nInstaller: $target" -ForegroundColor Green
    Write-Host ('Size: {0:N1} MB' -f ((Get-Item $target).Length / 1MB))
    Write-Host 'Run it, set the administrator password, then check the list in README.md.'
} finally {
    Pop-Location
}
