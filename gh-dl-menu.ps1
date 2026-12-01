<#
gh-dl-menu.ps1 - gh-dl 命令行交互菜单（v2.1.0）
双击「启动-命令行.bat」进入，按序号选操作，不用记参数。
所有实际下载/克隆动作仍由同目录的 gh-dl.ps1 完成。
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:Version = '2.1.0'
$script:Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:Core    = Join-Path $script:Root 'gh-dl.ps1'
$script:CacheDir = Join-Path $script:Root '.cache'
$script:LastFile = Join-Path $script:CacheDir 'menu-last.txt'

function Get-PsExe {
    $c = Get-Command pwsh.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
}

function Get-LastValue([string]$key) {
    if (-not (Test-Path $script:LastFile)) { return '' }
    $line = Select-String -Path $script:LastFile -Pattern ("^{0}=(.*)$" -f [regex]::Escape($key)) |
            Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value }
    return ''
}

function Save-LastValue([string]$key, [string]$val) {
    if ([string]::IsNullOrWhiteSpace($val)) { return }
    if (-not (Test-Path $script:CacheDir)) { New-Item -ItemType Directory -Path $script:CacheDir -Force | Out-Null }
    $map = @{}
    if (Test-Path $script:LastFile) {
        foreach ($l in Get-Content $script:LastFile) {
            if ($l -match '^([^=]+)=(.*)$') { $map[$Matches[1]] = $Matches[2] }
        }
    }
    $map[$key] = $val
    $out = foreach ($k in $map.Keys) { "$k=$($map[$k])" }
    Set-Content -Path $script:LastFile -Value $out -Encoding UTF8
}

function Read-Repo {
    $def = Get-LastValue 'repo'
    if ($def) { $hint = "（回车沿用 $def）" } else { $hint = '' }
    $v = Read-Host "仓库 owner/repo$hint"
    if ([string]::IsNullOrWhiteSpace($v)) { $v = $def }
    if ([string]::IsNullOrWhiteSpace($v)) { throw '仓库不能为空' }
    $v = $v.Trim().TrimEnd('/')
    if ($v -match 'github\.com/([^/]+/[^/]+)') { $v = $Matches[1] }
    Save-LastValue 'repo' $v
    return $v
}

function Ask([string]$tip, [string]$def) {
    if ($def) { $tip = "$tip（默认 $def）" }
    $v = Read-Host $tip
    if ([string]::IsNullOrWhiteSpace($v)) { return $def }
    return $v.Trim()
}

function AskYes([string]$tip) {
    $v = Read-Host "$tip [y/N]"
    return ($v -match '^(y|Y|yes|YES|是)$')
}

function Invoke-Dl([string[]]$dlArgs) {
    if (-not (Test-Path $script:Core)) { Write-Host "找不到 gh-dl.ps1：$($script:Core)" -ForegroundColor Red; return }
    Write-Host ''
    Write-Host ("  > gh-dl.ps1 " + ($dlArgs -join ' ')) -ForegroundColor DarkGray
    Write-Host ''
    $exe = Get-PsExe
    & $exe -NoProfile -ExecutionPolicy Bypass -File $script:Core @dlArgs
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        Write-Host "`n  [退出码 $LASTEXITCODE]" -ForegroundColor Yellow
    }
}

function Show-Mirrors {
    $mf = Join-Path $script:Root 'mirrors.txt'
    if (-not (Test-Path $mf)) { return }
    $list = @(Get-Content $mf | Where-Object { $_ -match '^\s*https?://' -and $_ -notmatch '^\s*#' })
    Write-Host "  镜像源（$($list.Count) 个，按顺序优先尝试）："
    foreach ($m in $list) { Write-Host "    $m" -ForegroundColor DarkGray }
}

function Show-Menu {
    Clear-Host
    Write-Host ''
    Write-Host "  ============================================================" -ForegroundColor Cyan
    Write-Host "   gh-dl v$($script:Version)  GitHub 下载 / 克隆器 · 命令行菜单" -ForegroundColor Cyan
    Write-Host "  ============================================================" -ForegroundColor Cyan
    Write-Host ''
    Write-Host '   1  列出最新版的文件（看看有哪些资产可下）'
    Write-Host '   2  列出最近的版本号（tag）'
    Write-Host '   3  下载 Release 文件（按文件名匹配）'
    Write-Host '   4  下载 Release 文件（名字匹配到多个，全部下）'
    Write-Host '   5  只测速，看当前哪个镜像最快'
    Write-Host '   6  下载仓库里的单个源码文件（走 raw 通道）'
    Write-Host '   7  克隆仓库（默认浅克隆 depth=1）'
    Write-Host '   8  直接下载一个 GitHub 链接'
    Write-Host '   9  查看命令全量用法（README）'
    Write-Host '   m  查看镜像源列表'
    Write-Host '   0  退出'
    Write-Host ''
}

function Get-Asset { return Ask '文件名匹配（支持通配符，如 *x64-setup.exe）' '' }

function Get-Tag { $t = Ask '版本号（回车 = latest）' 'latest'; return $t }

function Get-OutDir {
    $d = Ask '保存到目录（回车 = 用户下载目录）' ''
    if ([string]::IsNullOrWhiteSpace($d)) { return @() }
    if (-not (Test-Path $d)) {
        if (AskYes "目录不存在，是否创建 $d") { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        else { throw '已取消' }
    }
    return @('-OutDir', $d)
}

while ($true) {
    Show-Menu
    $choice = Read-Host '  选择操作'
    if ([string]::IsNullOrEmpty($choice) -and [Console]::IsInputRedirected) { break }   # 输入流结束（管道/重定向）时正常收尾
    $choice = ($choice + '').Trim()
    try {
        switch ($choice) {
            '1' {
                $repo = Read-Repo
                Invoke-Dl @('-Repo', $repo, '-List')
            }
            '2' {
                $repo = Read-Repo
                Invoke-Dl @('-Repo', $repo, '-ListTags')
            }
            '3' {
                $repo  = Read-Repo
                $asset = Get-Asset
                if ([string]::IsNullOrWhiteSpace($asset)) { throw '文件名匹配不能为空' }
                $tag = Get-Tag
                $extra = Get-OutDir
                $a = @('-Repo', $repo, '-Tag', $tag, '-Asset', $asset)
                if ($extra.Count) { $a += $extra }
                if (AskYes '断点续传（已存在未下完的文件接着下）') { $a += '-Resume' }
                Invoke-Dl $a
            }
            '4' {
                $repo  = Read-Repo
                $asset = Get-Asset
                if ([string]::IsNullOrWhiteSpace($asset)) { throw '文件名匹配不能为空' }
                $tag = Get-Tag
                $extra = Get-OutDir
                $a = @('-Repo', $repo, '-Tag', $tag, '-Asset', $asset, '-All')
                if ($extra.Count) { $a += $extra }
                Invoke-Dl $a
            }
            '5' {
                $repo  = Read-Repo
                $asset = Get-Asset
                $tag = Get-Tag
                $a = @('-Repo', $repo, '-Tag', $tag, '-ProbeOnly')
                if (-not [string]::IsNullOrWhiteSpace($asset)) { $a += @('-Asset', $asset) }
                Invoke-Dl $a
            }
            '6' {
                $repo = Read-Repo
                $path = Ask '仓库内文件路径（如 package.json 或 src/main.rs）' ''
                if ([string]::IsNullOrWhiteSpace($path)) { throw '文件路径不能为空' }
                $ref = Ask '引用 ref（HEAD / 分支 / tag / commit，回车 = HEAD）' 'HEAD'
                $extra = Get-OutDir
                $a = @('-Repo', $repo, '-File', $path, '-Ref', $ref)
                if ($extra.Count) { $a += $extra }
                Invoke-Dl $a
            }
            '7' {
                $repo = Read-Repo
                $name = ($repo -split '/')[-1]
                $defDir = Join-Path (Join-Path $env:USERPROFILE 'Downloads') $name
                $dir = Ask '克隆到（回车 = 默认路径）' $defDir
                $a = @('-Clone', $repo, '-CloneDir', $dir)
                if (AskYes '浅克隆，只要最新代码、不要完整历史（推荐）') { $a += @('-Depth', '1') } else { $a += '-NoShallow' }
                $br = Ask '分支（回车 = 默认分支）' ''
                if ($br) { $a += @('-Branch', $br) }
                if (AskYes '克隆后打开所在文件夹') { $script:OpenAfter = $dir }
                Invoke-Dl $a
                if ($script:OpenAfter -and (Test-Path $script:OpenAfter)) { Start-Process explorer.exe $script:OpenAfter }
                $script:OpenAfter = $null
            }
            '8' {
                $u = Ask 'GitHub 下载链接（https://github.com/.../releases/download/...）' ''
                if ([string]::IsNullOrWhiteSpace($u)) { throw '链接不能为空' }
                $extra = Get-OutDir
                $a = @('-Url', $u)
                if ($extra.Count) { $a += $extra }
                Invoke-Dl $a
            }
            '9' {
                $rd = Join-Path $script:Root 'README.md'
                if (Test-Path $rd) { Start-Process notepad.exe $rd } else { Write-Host '缺 README.md' -ForegroundColor Yellow }
            }
            { $_ -eq 'm' -or $_ -eq 'M' } { Show-Mirrors }
            { $_ -eq '0' -or $_ -eq 'q' -or $_ -eq 'Q' } { Write-Host "`n  再见。`n"; break }
            default { Write-Host "`n  没有这个选项：$choice" -ForegroundColor Yellow }
        }
    }
    catch {
        Write-Host "`n  [跳过] $($_.Exception.Message)" -ForegroundColor Yellow
    }
    if ($choice -in @('0','q','Q')) { break }
    Write-Host ''
    $r = Read-Host '  按回车回到菜单（直接关窗口也行）'
    if ([string]::IsNullOrEmpty($r) -and [Console]::IsInputRedirected) { break }
}
