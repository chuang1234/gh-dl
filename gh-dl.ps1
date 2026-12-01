<#
gh-dl.ps1 - GitHub Release 多镜像测速下载器
作者：为你的实际网络环境定制（GitHub 直连约 9KB/s，走镜像约 10MB/s）

常用示例：
  # 列出某仓库最新版的所有文件
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -List

  # 下载最新版里名字匹配的文件
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Asset "*x64-setup.exe"

  # 指定版本 + 指定输出目录
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Tag v0.1.56 -Asset "*x64_en-US.msi" -OutDir D:\pkg

  # 只测速不下载，看当前哪个源最快
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Asset "*x64-setup.exe" -ProbeOnly

  # 直接给一个 GitHub 下载链接
  .\gh-dl.ps1 -Url "https://github.com/l0ng-ai/openidea/releases/download/v0.1.56/OpenIDEA_0.1.56_x64-setup.exe"
#>
[CmdletBinding()]
param(
    # GitHub 仓库，owner/name 形式
    [string]$Repo,
    # 版本号，默认 latest
    [string]$Tag = 'latest',
    # 文件名匹配，支持通配符；可传多个，任一命中即可
    [string[]]$Asset,
    # 直接指定 GitHub 下载链接（与 -Repo 二选一）
    [string]$Url,
    # 保存目录
    [string]$OutDir = "$env:USERPROFILE\Downloads",
    # 镜像列表文件，默认脚本同目录 mirrors.txt
    [string]$MirrorFile,
    # 每个源测速时长（秒）
    [int]$ProbeSeconds = 5,
    # 只测速不下
    [switch]$ProbeOnly,
    # 只列文件不下
    [switch]$List,
    # 跳过测速，直接用 mirrors.txt 里第一个能通的
    [switch]$NoProbe,
    # 忽略缓存，强制重新查询版本信息
    [switch]$NoCache,
    # 极简输出
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$ProgressPreference = 'SilentlyContinue'

# ---------- 输出工具 ----------
function Say($msg) { if (-not $Quiet) { Write-Host $msg } }
function Fail($msg) { Write-Host $msg -ForegroundColor Red; exit 1 }

# ---------- 加载镜像列表 ----------
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $MirrorFile) { $MirrorFile = Join-Path $scriptDir 'mirrors.txt' }

$defaultMirrors = @(
    'https://gh-proxy.com/'
    'https://ghfast.top/'
    'https://ghproxy.net/'
)

if (Test-Path -LiteralPath $MirrorFile) {
    $mirrors = Get-Content -LiteralPath $MirrorFile -Encoding UTF8 |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') -and $_ -match '^https?://' }
} else {
    $mirrors = $defaultMirrors
}
if (-not $mirrors) { $mirrors = $defaultMirrors }
# 保证以 / 结尾，方便拼地址
$mirrors = $mirrors | ForEach-Object { if ($_ -match '/$') { $_ } else { "$_/" } }

# ---------- GitHub API ----------
$script:cacheDir = Join-Path $scriptDir '.cache'

function Get-ApiHeaders {
    $headers = @{
        'User-Agent' = 'gh-dl-script'
        'Accept'     = 'application/vnd.github+json'
    }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "token $($env:GITHUB_TOKEN)" }
    return $headers
}

function Get-GhRelease {
    param([string]$Repository, [string]$ReleaseTag, [int]$CacheMinutes = 30)

    $key = ($Repository + '_' + $ReleaseTag) -replace '[^\w\.\-]', '_'
    $cachePath = Join-Path $script:cacheDir "$key.json"

    # 1) 命中新鲜缓存
    if (-not $NoCache -and (Test-Path -LiteralPath $cachePath)) {
        try {
            $c = Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if (((Get-Date) - [datetime]$c.time).TotalMinutes -lt $CacheMinutes) {
                Say "  （使用本地缓存，未调用 GitHub API）"
                return $c.release
            }
        } catch { }
    }

    # 2) 依次尝试：直连 API → 镜像代理 API
    $headers = Get-ApiHeaders
    $base = if ($ReleaseTag -eq 'latest') {
        "https://api.github.com/repos/$Repository/releases/latest"
    } else {
        "https://api.github.com/repos/$Repository/releases/tags/$ReleaseTag"
    }

    $candidates = @()
    foreach ($m in $mirrors) { $candidates += "$m$base" }
    $candidates += $base

    $errMsg = ''
    $rel = $null
    foreach ($uri in $candidates) {
        try {
            $rel = Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 40
            break
        } catch {
            $errMsg = $_.Exception.Message
            if ($errMsg -match 'rate limit') { continue }  # 限流就换下一个源
        }
    }

    # 3) latest 接口不含预发布版，失败时退回版本列表第一条
    if (-not $rel -and $ReleaseTag -eq 'latest') {
        Say "  latest 接口不可用，改为查版本列表…"
        $listBase = "https://api.github.com/repos/$Repository/releases?per_page=10"
        $listUris = @()
        foreach ($m in $mirrors) { $listUris += "$m$listBase" }
        $listUris += $listBase
        foreach ($uri in $listUris) {
            try {
                $all = Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 40
                if ($all -and $all.Count -gt 0) { $rel = $all[0]; break }
            } catch {
                $errMsg = $_.Exception.Message
            }
        }
    }

    if (-not $rel) {
        # 4) 全失败则用过期缓存兜底
        if (Test-Path -LiteralPath $cachePath) {
            Say "  GitHub API 不可用，改用旧缓存（版本可能不是最新）"
            Say "  原因: $errMsg"
            return (Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json).release
        }
        if ($errMsg -match 'rate limit') {
            Fail @"
GitHub API 被限流（未登录状态下按 IP 计数，共用出口很容易打满）。
三个办法任选其一：
  1. 设置环境变量 GITHUB_TOKEN=<你的 token> 后重跑，配额提到 5000/小时；
  2. 过一小时再试，或等自动缓存生效；
  3. 直接用 -Url 指定完整下载链接，这条路完全不依赖 API。
"@
        }
        Fail "获取版本信息失败: $errMsg"
    }

    # 5) 写缓存
    try {
        if (-not (Test-Path -LiteralPath $script:cacheDir)) { New-Item -ItemType Directory -Path $script:cacheDir -Force | Out-Null }
        @{ time = (Get-Date).ToString('s'); release = $rel } | ConvertTo-Json -Depth 12 -Compress |
            Set-Content -LiteralPath $cachePath -Encoding UTF8
    } catch { }

    return $rel
}

# ---------- 单源测速 ----------
function Measure-Speed {
    param([string]$Target, [int]$Seconds = 5)

    $tmp = [IO.Path]::GetTempFileName()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $raw = & curl.exe -s -L --ssl-no-revoke --max-time $Seconds -r 0-8388608 -o $tmp -w '%{http_code}|%{size_download}' $Target 2>$null
    $sw.Stop()

    $code = 0; $bytes = 0
    if ($raw -match '^(\d+)\|(\d+)$') {
        $code = [int]$Matches[1]
        $bytes = [long]$Matches[2]
    } elseif ($raw -match '^(\d+)$') {
        $code = [int]$raw
    }
    $sec = [math]::Max($sw.Elapsed.TotalSeconds, 0.001)
    if (Test-Path -LiteralPath $tmp) {
        if ($bytes -eq 0) { $bytes = (Get-Item -LiteralPath $tmp).Length }
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }

    [pscustomobject]@{
        Url     = $Target
        Code    = $code
        Bytes   = $bytes
        Seconds = [math]::Round($sec, 2)
        MBps    = [math]::Round(($bytes / 1MB) / $sec, 2)
    }
}

function Build-Sources {
    param([string]$PlainUrl)
    $list = [System.Collections.Generic.List[object]]::new()
    $list.Add([pscustomobject]@{ Name = 'GitHub 直连'; Url = $PlainUrl })
    foreach ($m in $mirrors) {
        $list.Add([pscustomobject]@{ Name = ($m.TrimEnd('/') -replace '^https?://', ''); Url = "$m$PlainUrl" })
    }
    return $list
}

function Probe-Sources {
    param($Sources, [int]$Seconds)

    Say "测速中（每源 ${Seconds}s，取前 8MB）…"
    $results = foreach ($s in $Sources) {
        $r = Measure-Speed -Target $s.Url -Seconds $Seconds
        $r | Add-Member -NotePropertyName Name -NotePropertyValue $s.Name -Force
        $r
    }
    $results |
        Sort-Object -Property @{ Expression = { if ($_.Bytes -gt 0) { $_.MBps } else { -1 } } } -Descending |
        ForEach-Object {
            if ($_.Bytes -gt 0) {
                Say ("  {0,-22} {1,7:N2} MB/s   {2,6:N2}s" -f $_.Name, $_.MBps, $_.Seconds)
            } else {
                Say ("  {0,-22} 不可用 (HTTP {1})" -f $_.Name, $_.Code)
            }
        }
    return ($results | Where-Object { $_.Bytes -gt 0 -and $_.MBps -gt 0 } |
            Sort-Object MBps -Descending)
}

# ---------- 入口 ----------
if (-not $Url -and -not $Repo) { Fail '请提供 -Repo owner/name 或 -Url "https://github.com/..."' }
if (-not $Url -and -not $Asset -and -not $List) { Fail '请用 -Asset 指定要下载的文件（支持通配符），或加 -List 先看有哪些文件' }

function Get-Sha256 {
    param([string]$Path)
    # 不依赖 Get-FileHash：部分精简版 PowerShell 没有该 cmdlet
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($fs)
        return ([BitConverter]::ToString($hash) -replace '-', '')
    } finally {
        $fs.Dispose(); $sha.Dispose()
    }
}

$assetInfo = $null

if ($Repo) {
    Say "查询版本信息: $Repo @ $Tag"
    $rel = Get-GhRelease -Repository $Repo -ReleaseTag $Tag
    Say "  版本: $($rel.tag_name)  (发布 $($rel.published_at))"

    if ($List) {
        Say ''
        Say ("{0,-52} {1,10}" -f '文件名', '大小（MB）')
        Say ('-' * 66)
        foreach ($a in $rel.assets) {
            Say ("{0,-52} {1,9:N2}" -f $a.name, ($a.size / 1MB))
        }
        Say ''
        Say "共 $($rel.assets.Count) 个文件。用 -Asset 加通配符挑选，例如 -Asset '*x64*.exe'"
        exit 0
    }

    $patterns = $Asset
    if (-not $patterns) { Fail '未指定 -Asset' }

    $matched = [System.Collections.Generic.List[object]]::new()
    foreach ($a in $rel.assets) {
        $hit = $false
        foreach ($p in $patterns) {
            if ($a.name -like $p) { $hit = $true; break }
        }
        if (-not $hit) {
            # 没写通配符时按包含处理
            foreach ($p in $patterns) {
                if ($p -notmatch '[*?\[]' -and $a.name -like "*$p*") { $hit = $true; break }
            }
        }
        if ($hit -and -not ($matched | Where-Object { $_.name -eq $a.name })) {
            $matched.Add($a)
        }
    }

    if ($matched.Count -eq 0) { Fail "没有文件名匹配 $($patterns -join ', ')，先跑一次 -List 看看" }
    if ($matched.Count -gt 1) {
        Say "匹配到 $($matched.Count) 个文件，取第一个；如需精确请缩小 -Asset："
        foreach ($m in $matched) { Say "  - $($m.name)" }
    }

    $assetInfo = $matched[0]
    $Url = $assetInfo.browser_download_url
    Say "  目标文件: $($assetInfo.name)  ($([math]::Round($assetInfo.size/1MB,2)) MB)"
}

$sources = Build-Sources -PlainUrl $Url

$ordered = $null
if ($NoProbe) {
    # 不测速：先试镜像第一个能返回的
    foreach ($s in $sources) {
        $r = Measure-Speed -Target $s.Url -Seconds 3
        if ($r.Bytes -gt 0) { $ordered = @($r | Add-Member -NotePropertyName Name -NotePropertyValue $s.Name -PassThru); break }
    }
} else {
    $ordered = Probe-Sources -Sources $sources -Seconds $ProbeSeconds
}

if (-not $ordered -or $ordered.Count -eq 0) { Fail '所有下载源都不可用，检查网络或 mirrors.txt' }

if ($ProbeOnly) { Say ''; Say "最快: $($ordered[0].Name)  $($ordered[0].MBps) MB/s"; exit 0 }

# ---------- 下载 ----------
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$fileName = if ($assetInfo) { $assetInfo.name } else { [IO.Path]::GetFileName(([uri]$Url).AbsolutePath) }
$dst = Join-Path $OutDir $fileName

Say ''
Say "开始下载 → $dst"

$ok = $false
foreach ($cand in $ordered) {
    Say "  使用 $($cand.Name) …"
    & curl.exe -L -sS --ssl-no-revoke --progress-bar --retry 3 --retry-delay 2 --connect-timeout 20 -o $dst $cand.Url
    if ($LASTEXITCODE -ne 0) { Say "  该源失败(exit $LASTEXITCODE)，换下一个"; continue }

    if ($assetInfo -and (Get-Item -LiteralPath $dst).Length -ne $assetInfo.size) {
        Say "  大小不符（本地 $((Get-Item -LiteralPath $dst).Length) / 期望 $($assetInfo.size)），换下一个"
        continue
    }
    $ok = $true
    break
}

if (-not $ok) { Fail '下载失败，所有源均未成功' }

$f = Get-Item -LiteralPath $dst
Say ''
Say "完成: $($f.FullName)"
Say "大小: $($f.Length) 字节 ($([math]::Round($f.Length/1MB,2)) MB)"
if ($assetInfo -and $f.Length -eq $assetInfo.size) { Say "大小校验: 通过（与 GitHub 官方一致）" }
Say "SHA256: $(Get-Sha256 -Path $dst)"
