# 从私有化前的同版本源码生成 Android 账号同步核心。
# 仅在本地构建环境使用；不会自动提交或推送，也不构建桌面平台。
[CmdletBinding()]
param(
    [string]$UpstreamCoreCommit = '11f463a99b486b339192e5cdc8b9ff55d6ab5850',
    [string]$PatchPath = (Join-Path $PSScriptRoot '..\core-patches\fanqie-account-sync-v1.patch')
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$build = Join-Path $root '.build\fanqie-core'
$ndk = Join-Path $root '.build\android-sdk\ndk\28.2.13676358'
$rustHome = Join-Path $root '.build\cargo-home'
$rustupHome = Join-Path $root '.build\rustup-home'
$versionLine = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\S+)$'
if (-not $versionLine) { throw '无法读取 pubspec 版本' }
$version = $versionLine.Matches[0].Groups[1].Value

if (-not (Test-Path (Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin'))) {
    throw "缺少 Android NDK：$ndk"
}
$env:CARGO_HOME = $rustHome
$env:RUSTUP_HOME = $rustupHome
$cargo = Join-Path $rustHome 'bin\cargo.exe'
if (-not (Test-Path $cargo)) { throw "缺少本地 Rust cargo：$cargo" }

New-Item -ItemType Directory -Force $build | Out-Null
$source = $build
if (-not (Test-Path (Join-Path $source 'rust\Cargo.toml'))) {
    # archive 来自当前仓库仍保留的私有化前提交，不需要重新引入全部历史。
    git archive $UpstreamCoreCommit rust native | tar -x -C $build
    if ($LASTEXITCODE -ne 0) { throw '恢复核心源码失败' }
}

# 该目录是一次性构建树：每次都恢复补丁涉及的基线文件，避免旧版补丁残留。
git archive $UpstreamCoreCommit rust/src/dispatch.rs rust/src/endpoints/mod.rs rust/src/endpoints/comments.rs |
    tar -x -C $source
if ($LASTEXITCODE -ne 0) { throw '恢复核心补丁基线失败' }
foreach ($generated in @(
    'rust/src/endpoints/account_sync.rs',
    'rust/src/endpoints/hongguo_account.rs',
    'rust/tests/fanqie_account_sync_contract.rs',
    'rust/tests/hongguo_account_contract.rs'
)) {
    $generatedPath = Join-Path $source $generated
    if (Test-Path $generatedPath) { Remove-Item $generatedPath -Force }
}

# .build 位于主仓库的忽略目录内；若构建树没有独立 Git 元数据，git -C 会
# 向上发现应用仓库并按主仓库前缀解释补丁。初始化局部仓库确保只改构建树。
if (-not (Test-Path (Join-Path $source '.git'))) {
    git -C $source init -q
    if ($LASTEXITCODE -ne 0) { throw '初始化核心构建树失败' }
}
git -C $source apply --check $PatchPath
if ($LASTEXITCODE -ne 0) { throw '账号同步补丁与当前核心基线不匹配' }
git -C $source apply $PatchPath
if ($LASTEXITCODE -ne 0) { throw '应用账号同步补丁失败' }

$toolchain = Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin'
$targets = @(
    @{ Rust = 'aarch64-linux-android'; Cc = 'aarch64-linux-android21-clang.cmd'; Artifact = 'android-arm64' },
    @{ Rust = 'armv7-linux-androideabi'; Cc = 'armv7a-linux-androideabi21-clang.cmd'; Artifact = 'android-armv7' }
)

foreach ($target in $targets) {
    $linker = Join-Path $toolchain $target.Cc
    $env:CC = $linker
    $env:AR = Join-Path $toolchain 'llvm-ar.exe'
    $env:PATH = "$toolchain;$env:PATH"
    # Cargo 不会只凭 CC 推断 Android linker，必须按 target 显式指定。
    $targetEnv = $target.Rust.ToUpperInvariant().Replace('-', '_')
    Set-Item -Path "Env:CARGO_TARGET_${targetEnv}_LINKER" -Value $linker
    # 两个 ABI 都显式使用 16 KB ELF 页对齐，避免 armv7 默认退回 4 KB。
    $env:RUSTFLAGS = '-C link-arg=-Wl,-z,max-page-size=16384'
    & $cargo build --manifest-path (Join-Path $source 'rust\Cargo.toml') `
        --release --target $target.Rust
    if ($LASTEXITCODE -ne 0) { throw "$($target.Rust) 核心构建失败" }
    $output = Join-Path $source "rust\target\$($target.Rust)\release\libfqapi_core.so"
    $destination = Join-Path $root "prebuilt\core\fqapi_core-$version-$($target.Artifact).so"
    Copy-Item $output $destination -Force
    Write-Host "已生成 $destination"
}
