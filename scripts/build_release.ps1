# Anime Client 发布构建脚本（S6）
#
#   powershell -ExecutionPolicy Bypass -File scripts\build_release.ps1
#
# 产出（dist\）：
#   AnimeClient-<ver>-portable\       便携目录（直接双击 exe）
#   AnimeClient-<ver>-portable.zip    便携压缩包
#   AnimeClient-Setup-<ver>.exe       安装包（Inno Setup）
#   anime-client\                     运行时用的那份（和 Release 同步）

param(
    [switch]$SkipBuild,
    [switch]$SkipInstaller,
    [switch]$NoZip
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root

# 1) 版本号：以 pubspec.yaml 的 version 为准（0.6.0+6 -> 0.6.0）
$versionLine = (Select-String -Path 'pubspec.yaml' -Pattern '^version:\s*(.+)$').Matches[0].Groups[1].Value.Trim()
$version = $versionLine.Split('+')[0]
Write-Host "== Anime Client $version =="

# 2) 构建 Windows release
if (-not $SkipBuild) {
    $flutter = (Get-Command flutter.bat -CommandType Application -ErrorAction Stop).Source
    & $flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw 'flutter build 失败' }
}

$release = 'build\windows\x64\runner\Release'
if (-not (Test-Path "$release\anime_client.exe")) { throw "找不到 $release\anime_client.exe" }

# 3) 便携目录
$portable = "dist\AnimeClient-$version-portable"
if (Test-Path $portable) { Remove-Item $portable -Recurse -Force }
New-Item -ItemType Directory -Path $portable -Force | Out-Null
Copy-Item "$release\*" $portable -Recurse -Force
Copy-Item 'LICENSE', 'NOTICE.md', 'README.md' $portable -Force
Write-Host "portable: $portable"

# 4) 便携 zip
if (-not $NoZip) {
    $zip = "dist\AnimeClient-$version-portable.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path "$portable\*" -DestinationPath $zip
    Write-Host "zip: $zip"
}

# 5) 安装包（Inno Setup 6）
if (-not $SkipInstaller) {
    $iscc = 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
    if (-not (Test-Path $iscc)) { throw "找不到 Inno Setup 的 ISCC.exe：$iscc" }
    & $iscc 'installer\anime-client.iss' "/DAppVersion=$version"
    if ($LASTEXITCODE -ne 0) { throw 'ISCC 编译安装包失败' }
    Write-Host "installer: dist\AnimeClient-Setup-$version.exe"
}

# 6) 同步运行时目录（如果它在被占用，就提示一下不停脚本）
$live = 'dist\anime-client'
try {
    if (Test-Path $live) { Remove-Item $live -Recurse -Force }
    New-Item -ItemType Directory -Path $live -Force | Out-Null
    Copy-Item "$release\*" $live -Recurse -Force
} catch {
    Write-Warning "dist\anime-client 被占用（程序在跑），跳过同步：$($_.Exception.Message)"
}

# 7) 汇总
Get-ChildItem dist | Select-Object Name, Length | Format-Table -AutoSize
$setup = "dist\AnimeClient-Setup-$version.exe"
if (Test-Path $setup) {
    Get-FileHash $setup -Algorithm SHA256 | Select-Object Hash, Path | Format-List
}
