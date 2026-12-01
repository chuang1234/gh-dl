<#
selftest.ps1 — gh-dl 自检入口（双击 自检.bat 调用）

解决一个常见误解：.ps1 文件在 Windows 上默认被关联到记事本，双击只会打开文本，
不会执行。所以所有自检都从这里进：它自己用 powershell -File 正确调起界面程序。

参数：
  -Choice 1|2|3|0   跳过菜单直接执行某一项（供脚本化调用）
#>
[CmdletBinding()]
param([ValidateSet('0','1','2','3')][string]$Choice)

$ErrorActionPreference = 'Continue'
$root   = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ui     = Join-Path $root 'gh-dl-ui.ps1'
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
    Write-Host '>>> 布局自检：窗口显示一次，打印每个控件的实际尺寸' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -NoShow
}

function Invoke-DownloadTest {
    Write-Host ''
    Write-Host '>>> 功能自检：列表 → 并行测速 → 下载 → 校验（会真的下一个文件）' -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $ui -AutoTest -AutoQuit
    Show-Log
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

function Show-Menu {
    Write-Host ''
    Write-Host '=========================================' -ForegroundColor DarkCyan
    Write-Host ' gh-dl 自检工具' -ForegroundColor White
    Write-Host '=========================================' -ForegroundColor DarkCyan
    Write-Host '  1  布局自检  （窗口尺寸与控件布局，不联网）'
    Write-Host '  2  功能自检  （列表/测速/下载/校验，约 10-30 秒）'
    Write-Host '  3  克隆自检  （镜像浅克隆一个测试仓库，约 20-40 秒）'
    Write-Host '  0  退出'
    Write-Host ''
}

if (-not (Test-Path -LiteralPath $ui)) {
    Write-Host "找不到 gh-dl-ui.ps1（应与本文件同目录）：$ui" -ForegroundColor Red
    if (-not $Choice) { Read-Host '按回车退出' }
    exit 1
}

if ($Choice) {
    switch ($Choice) {
        '1' { Invoke-Layout }
        '2' { Invoke-DownloadTest }
        '3' { Invoke-CloneTest }
        '0' { exit 0 }
    }
    exit 0
}

while ($true) {
    Show-Menu
    Write-Host '请选择: ' -NoNewline
    $c = Read-Host
    switch ($c.Trim()) {
        '1' { Invoke-Layout }
        '2' { Invoke-DownloadTest }
        '3' { Invoke-CloneTest }
        '0' { Write-Host '已退出。' -ForegroundColor DarkGray; exit 0 }
        default { Write-Host '请输入 0/1/2/3。' -ForegroundColor Yellow }
    }
    Write-Host ''
    Write-Host '按回车返回菜单…' -NoNewline
    $null = Read-Host
}
