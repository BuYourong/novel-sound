# 兼容旧命令的账号核心构建入口。
# 账号协议已迁移到独立 account-core crate，不再拉取上游 fqapi_core 或应用补丁。
# 新脚本默认只生成 account-core/dist，不会自动替换 prebuilt 中的已验证制品。
[CmdletBinding()]
param(
    # 保留旧参数以兼容已有命令；主核心现在直接使用官方预编译库。
    [string]$UpstreamCoreCommit = '',
    [string]$PatchPath = '',
    [string]$CoreVersion = '',
    [switch]$SkipMainCore,
    [switch]$WindowsOnly
)

$ErrorActionPreference = 'Stop'
if ($UpstreamCoreCommit -or $PatchPath -or $CoreVersion) {
    Write-Warning 'UpstreamCoreCommit/PatchPath/CoreVersion 已废弃：账号库不再从 fqapi_core 补丁构建。'
}
if (-not $SkipMainCore -and -not $WindowsOnly) {
    Write-Host '主核心请使用 prepare_core.cjs 选择官方版本；本入口只构建独立账号库。'
}

$buildAccount = Join-Path $PSScriptRoot 'build_account_core.ps1'
$targets = if ($WindowsOnly) { @('windows-x64') } else { @('android-arm64', 'android-armv7') }
& $buildAccount -Target $targets
if ($LASTEXITCODE -ne 0) {
    throw "独立账号核心构建失败（退出码 $LASTEXITCODE）"
}
