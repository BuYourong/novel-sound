# Build the standalone account crate without the upstream fqapi_core tree.
# Windows x64 is the default. Android arm64/armv7 use NDK 28.2.13676358 and
# 16 KiB ELF page alignment. Outputs stay in account-core/dist by default;
# this script never replaces files under prebuilt/.
[CmdletBinding()]
param(
    [ValidateSet('windows-x64', 'android-arm64', 'android-armv7')]
    [string[]]$Target = @('windows-x64'),

    # Skip cargo test when packaging an already-verified revision.
    [switch]$SkipTests,

    # Use only the repository's populated Cargo registry cache.
    [switch]$Offline,

    [string]$OutputDir = (Join-Path $PSScriptRoot '..\account-core\dist')
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$crate = Join-Path $root 'account-core'
$manifest = Join-Path $crate 'Cargo.toml'
$cargoHome = Join-Path $root '.build\cargo-home'
$rustupHome = Join-Path $root '.build\rustup-home'
$cargo = Join-Path $cargoHome 'bin\cargo.exe'
$ndk = Join-Path $root '.build\android-sdk\ndk\28.2.13676358'

if (-not (Test-Path $manifest)) { throw "缺少独立账号 crate：$manifest" }
if (-not (Test-Path $cargo)) { throw "缺少仓库 Rust cargo：$cargo" }

$env:CARGO_HOME = $cargoHome
$env:RUSTUP_HOME = $rustupHome
if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $root $OutputDir
}
$OutputDir = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $OutputDir | Out-Null

function Invoke-Cargo {
    param([string[]]$Arguments)
    if ($Offline) { $Arguments += '--offline' }
    & $cargo @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "cargo $($Arguments -join ' ') 失败（退出码 $LASTEXITCODE）"
    }
}

if (-not $SkipTests) {
    Invoke-Cargo @('test', '--manifest-path', $manifest, '--locked')
}

$hostTarget = 'x86_64-pc-windows-msvc'
$toolchainBin = Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin'

foreach ($targetName in $Target) {
    # Do not leak Android compiler/linker variables into the MSVC build.
    Remove-Item Env:CC -ErrorAction SilentlyContinue
    Remove-Item Env:CXX -ErrorAction SilentlyContinue
    Remove-Item Env:AR -ErrorAction SilentlyContinue
    Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
    Get-ChildItem Env:CARGO_TARGET_*_LINKER -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue

    $isAndroid = $targetName -like 'android-*'
    if ($isAndroid) {
        if (-not (Test-Path $toolchainBin)) { throw "缺少 Android NDK：$ndk" }
        $rustTarget = if ($targetName -eq 'android-arm64') {
            'aarch64-linux-android'
        } else {
            'armv7-linux-androideabi'
        }
        $api = '21'
        $ccName = if ($targetName -eq 'android-arm64') {
            "aarch64-linux-android$api-clang.cmd"
        } else {
            "armv7a-linux-androideabi$api-clang.cmd"
        }
        $linker = Join-Path $toolchainBin $ccName
        if (-not (Test-Path $linker)) { throw "缺少 NDK linker：$linker" }

        $env:CC = $linker
        $env:CXX = Join-Path $toolchainBin ($ccName -replace 'clang\.cmd$', 'clang++.cmd')
        $env:AR = Join-Path $toolchainBin 'llvm-ar.exe'
        $env:PATH = "$toolchainBin;$env:PATH"
        $targetEnv = $rustTarget.ToUpperInvariant().Replace('-', '_')
        Set-Item -Path "Env:CARGO_TARGET_${targetEnv}_LINKER" -Value $linker
        # Both ABIs, especially armv7, must ship with 16 KiB ELF alignment.
        $env:RUSTFLAGS = '-C link-arg=-Wl,-z,max-page-size=16384'
        $cargoTarget = $rustTarget
        $artifact = Join-Path $crate "target\$rustTarget\release\libfq_account_core.so"
        $destination = Join-Path $OutputDir "fq_account_core-$targetName.so"
    } else {
        $cargoTarget = $hostTarget
        $artifact = Join-Path $crate "target\$cargoTarget\release\fq_account_core.dll"
        $destination = Join-Path $OutputDir 'fq_account_core-windows-x64.dll'
    }

    Invoke-Cargo @(
        'build', '--manifest-path', $manifest, '--release', '--locked',
        '--lib', '--target', $cargoTarget
    )
    if (-not (Test-Path $artifact)) { throw "构建成功但未找到产物：$artifact" }
    Copy-Item $artifact $destination -Force

    if ($isAndroid) {
        $readelf = Join-Path $toolchainBin 'llvm-readelf.exe'
        if (Test-Path $readelf) {
            $loads = & $readelf -lW $destination | Select-String -Pattern '^\s*LOAD\s'
            $misaligned = @($loads | Where-Object {
                # Program header columns end with Align; 0x4000 = 16 KiB.
                $_.Line.Trim() -notmatch '\s0x4000\s*$'
            })
            if ($loads.Count -eq 0 -or $misaligned.Count -gt 0) {
                throw "Android 产物未确认所有 LOAD 段均为 16 KiB 对齐：$destination"
            }
        } else {
            Write-Warning "未找到 llvm-readelf，未自动核验 16 KiB 对齐：$readelf"
        }
    }

    $size = (Get-Item $destination).Length
    Write-Host "已生成 $destination ($([math]::Round($size / 1MB, 2)) MiB)"
}
