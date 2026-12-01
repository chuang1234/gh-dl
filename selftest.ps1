<#
selftest.ps1 — gh-dl 自检入口（双击 自检.bat 调用）

解决一个常见误解：.ps1 文件在 Windows 上默认被关联到记事本，双击只会打开文本，
不会执行。所以所有自检都从这里进：它自己用 powershell -File 正确调起界面程序。

参数：
  -Choice 0..8   跳过菜单直接执行某一项（供脚本化调用）
#>
[CmdletBinding()]
param([ValidateSet('0','1','2','3','4','5','6','7','8')][string]$Choice)

$ErrorActionPreference = 'Continue'
$root   = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ui     = Join-Path $root 'gh-dl-ui.ps1'
$cli    = Join-Path $root 'gh-dl.ps1'
$log    = Join-Path $root 'gh-dl-ui.log'
$psExe  = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' }
          else { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }

function Show-Log {
    Start-Sleep -Seconds 1
    if (Test-Path -LiteralPath $log) {
        Write-Host ''
        Write-Host '--- 界面日志 ---' -ForegroundColor DarkGray
        Get-Content -LiteralPath $log -Encoding UTF8 | ForEach-Object { Write-Host "  $_" }
        Write-Host '---------------' -ForegroundColor DarkGray
    }
}

function Invoke-Layout {
    Write-Host ''
    Write-Host '>>> 布局自检：窗口显示一次，打印三个页签里每个控件的实际尺寸' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -NoShow
}

function Invoke-DownloadTest {
    Write-Host ''
    Write-Host '>>> 功能自检：列表 → 并行测速 → 下载 → 校验（会真的下一个文件）' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoTest -AutoQuit
    Show-Log
}

function Invoke-BatchTest {
    Write-Host ''
    Write-Host '>>> 批量自检：把 v0.1.56 里所有 *.sig 排队下载（18 个小文件）' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoBatch -AutoQuit
    Show-Log
    $dir = Join-Path $env:TEMP 'ghdl-batch-test'
    if (Test-Path -LiteralPath $dir) {
        $n = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue).Count
        Write-Host "  落盘文件数: $n" -ForegroundColor Green
    }
}

function Invoke-VersionsTest {
    Write-Host ''
    Write-Host '>>> 版本列表自检：拉最近 20 个版本并填进下拉框' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoVersions -AutoQuit
    Show-Log
}

function Invoke-FileTest {
    $def = Join-Path $env:TEMP 'ghdl-selftest-file'
    Write-Host ''
    Write-Host '>>> 仓库单文件自检：下载 l0ng-ai/openidea 的 package.json' -ForegroundColor Cyan
    Write-Host "    保存目录（回车用默认 $def）: " -NoNewline
    $dir = Read-Host
    if (-not $dir) { $dir = $def }
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoFile $dir -AutoQuit
    Show-Log
    $f = Join-Path $dir 'package.json'
    if (Test-Path -LiteralPath $f) {
        Write-Host ("  已下载: $f  ({0} 字节)" -f (Get-Item -LiteralPath $f).Length) -ForegroundColor Green
    }
}

function Invoke-GitAccelTest {
    Write-Host ''
    Write-Host '>>> git 加速自检：在临时 git 配置文件里写入 insteadOf（不改你的 ~/.gitconfig）' -ForegroundColor Cyan
    $cfg = Join-Path $env:TEMP 'ghdl-selftest-gitconfig'
    Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
    $env:GIT_CONFIG_GLOBAL = $cfg
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoGitAccel -AutoQuit
    Show-Log
    if (Test-Path -LiteralPath $cfg) {
        Write-Host '  写入结果：' -ForegroundColor Green
        Get-Content -LiteralPath $cfg | ForEach-Object { Write-Host "    $_" }
    }
}

function Invoke-CloneTest {
    $def = Join-Path $env:TEMP 'ghdl-selftest-clone'
    Write-Host ''
    Write-Host ">>> 克隆自检：走镜像浅克隆 l0ng-ai/openidea" -ForegroundColor Cyan
    Write-Host "    目标目录（回车用默认 $def）: " -NoNewline
    $dir = Read-Host
    if (-not $dir) { $dir = $def }
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoClone $dir -AutoQuit
    Show-Log
    $repo = Join-Path $dir 'openidea'
    if (Test-Path -LiteralPath (Join-Path $repo '.git')) {
        $git = (Get-Command git.exe -ErrorAction SilentlyContinue).Source
        if (-not $git) { $git = Join-Path $env:ProgramFiles 'Git\cmd\git.exe' }
        $head = & $git -C $repo rev-parse --short HEAD 2>$null
        Write-Host "  仓库 HEAD: $head" -ForegroundColor Green
    }
}

function Invoke-CliTest {
    Write-Host ''
    Write-Host '>>> 命令行版自检：-ListTags / -File / -List' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $cli -Repo l0ng-ai/openidea -ListTags
    Write-Host ''
    $dir = Join-Path $env:TEMP 'ghdl-selftest-cli'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $cli -Repo l0ng-ai/openidea -File package.json -OutDir $dir -NoProbe
}

function Show-Menu {
    Write-Host ''
    Write-Host '=========================================' -ForegroundColor DarkCyan
    Write-Host ' gh-dl v2.1.0 自检工具' -ForegroundColor White
    Write-Host '=========================================' -ForegroundColor DarkCyan
    Write-Host '  1  布局自检      （三个页签的控件尺寸，不联网）'
    Write-Host '  2  下载自检      （列表/测速/下载/校验，约 10-30 秒）'
    Write-Host '  3  克隆自检      （镜像浅克隆测试仓库，约 20-40 秒）'
    Write-Host '  4  批量自检      （排队下载 18 个 *.sig 小文件）'
    Write-Host '  5  版本列表自检  （拉取最近 20 个版本填进下拉框）'
    Write-Host '  6  仓库文件自检  （raw 通道下载单个源码文件）'
    Write-Host '  7  git 加速自检  （写临时 git 配置，不动你的 ~/.gitconfig）'
    Write-Host '  8  命令行版自检  （-ListTags / -File / -List）'
    Write-Host '  0  退出'
    Write-Host ''
}

if (-not (Test-Path -LiteralPath $ui)) {
    Write-Host "找不到 gh-dl-ui.ps1（应与本文件同目录）：$ui" -ForegroundColor Red
    if (-not $Choice) { Read-Host '按回车退出' }
    exit 1
}

function Invoke-Choice([string]$c) {
    switch ($c) {
        '1' { Invoke-Layout }
        '2' { Invoke-DownloadTest }
        '3' { Invoke-CloneTest }
        '4' { Invoke-BatchTest }
        '5' { Invoke-VersionsTest }
        '6' { Invoke-FileTest }
        '7' { Invoke-GitAccelTest }
        '8' { Invoke-CliTest }
        '0' { Write-Host '已退出。' -ForegroundColor DarkGray; exit 0 }
    }
}

if ($Choice) {
    Invoke-Choice $Choice
    exit 0
}

while ($true) {
    Show-Menu
    Write-Host '请选择: ' -NoNewline
    $c = Read-Host
    $c = $c.Trim()
    if ($c -notmatch '^[0-8]$') { Write-Host '请输入 0-8。' -ForegroundColor Yellow; continue }
    Invoke-Choice $c
    Write-Host ''
    Write-Host '按回车返回菜单…' -NoNewline
    $null = Read-Host
}
