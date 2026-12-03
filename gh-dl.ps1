<#
gh-dl.ps1 - GitHub 多镜像测速下载 / 克隆器  （v2.4.10）
作者：为你的实际网络环境定制（GitHub 直连约 9KB/s，走镜像约 10MB/s）

常用示例：
  # 列出某仓库最新版的所有文件
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -List

  # 看最近 10 个版本，挑一个再下
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -ListTags

  # 下载最新版里名字匹配的文件
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Asset "*x64-setup.exe"

  # 指定版本 + 指定输出目录
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Tag v0.1.56 -Asset "*x64_en-US.msi" -OutDir D:\pkg

  # 匹配到多个时全部下（批量）
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Asset "*.json" -All

  # 下载仓库里的单个源码文件（走 raw 镜像，不需要 release）
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -File package.json
  .\gh-dl.ps1 -Repo l0ng-ai/openidea -Ref v0.1.56 -File src/main.rs

  # 克隆（镜像加速，失败自动回退直连）
  .\gh-dl.ps1 -Clone l0ng-ai/openidea -Depth 1
  .\gh-dl.ps1 -Clone l0ng-ai/openidea -Branch dev -NoShallow -Recurse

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
    # 下载仓库里的单个文件（相对路径），配合 -Ref
    [string]$File,
    # 下载 -File 时用的 ref：分支 / tag / commit，默认 HEAD（跟仓库默认分支）
    [string]$Ref = 'HEAD',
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
    # 列出最近 10 个版本（tag）
    [switch]$ListTags,
    # 匹配到多个文件时全部下载
    [switch]$All,
    # 断点续传（文件已存在且比预期小的时候接着下）
    [switch]$Resume,
    # 严格模式：大小或 SHA256 与 GitHub 元数据不一致时按失败处理
    [switch]$Strict,
    # 跳过 SHA256 校验（默认有 digest 就校验）
    [switch]$NoVerify,
    # 跳过测速，直接用 mirrors.txt 里第一个能通的
    [switch]$NoProbe,
    # 忽略缓存，强制重新查询版本信息
    [switch]$NoCache,
    # 克隆仓库（与 -Repo/-Url/-File 互斥）
    [string]$Clone,
    # 克隆到哪个目录
    [string]$CloneDir = "$env:USERPROFILE\source\repos",
    # 克隆指定分支
    [string]$Branch,
    # 浅克隆层数
    [int]$Depth = 1,
    # 不做浅克隆（拉全历史）
    [switch]$NoShallow,
    # 克隆时递归子模块
    [switch]$Recurse,
    # 极简输出
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$ProgressPreference = 'SilentlyContinue'

# ---------- 输出工具 ----------
function Say($msg) { if (-not $Quiet) { Write-Host $msg } }
function Warn($msg) { Write-Host $msg -ForegroundColor Yellow }
function Fail($msg) { Write-Host $msg -ForegroundColor Red; exit 1 }

# ---------- 加载镜像列表 ----------
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $MirrorFile) { $MirrorFile = Join-Path $scriptDir 'mirrors.txt' }

$defaultMirrors = @(
    'https://gh-proxy.com/'
)

function Read-MirrorFile {
    param([string]$Path)
    $out = @()
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    foreach ($ln in @(Get-Content -LiteralPath $Path -Encoding UTF8)) {
        $s = $ln.Trim()
        if (-not $s -or $s.StartsWith('#') -or $s -notmatch '^https?://') { continue }
        $n = $s.TrimEnd('/') + '/'
        $out += $n
    }
    return @($out)
}

$userMirrorFile = Join-Path $scriptDir 'mirrors-user.txt'
$offMirrorFile = Join-Path $scriptDir 'mirrors-off.txt'

$offList = @(Read-MirrorFile $offMirrorFile)
$builtin = @(Read-MirrorFile $MirrorFile)
$custom = @(Read-MirrorFile $userMirrorFile)
if (-not $builtin) { $builtin = $defaultMirrors }
$mirrors = @($builtin + $custom | Where-Object { $offList -notcontains $_ } | Select-Object -Unique)
if (-not $mirrors) { $mirrors = $defaultMirrors }
# 保证以 / 结尾，方便拼地址
$mirrors = @($mirrors | ForEach-Object { if ($_ -match '/$') { $_ } else { "$_/" } })

# ---------- GitHub API ----------
$script:cacheDir = Join-Path $scriptDir '.cache'

# 把 https://github.com/owner/repo(.git)、git@github.com:owner/repo 统一成 owner/repo
function ConvertTo-RepoSlug([string]$s) {
    if (-not $s) { return $s }
    $s = $s.Trim()
    if ($s -match 'github\.com[:/]+([^/\s]+)/([^/\s]+)') { $s = "$($Matches[1])/$($Matches[2])" }
    $s = $s.TrimEnd('/') -replace '\.git$', ''
    return $s
}

function Test-RateLimited([string]$msg) {
    if (-not $msg) { return $false }
    return ($msg -match 'rate limit' -or $msg -match '403' -or $msg -match '已禁止' -or $msg -match 'Forbidden')
}

function Get-RateHint {
    if ($script:RateLimitReset) {
        $min = [math]::Round((([datetime]$script:RateLimitReset) - (Get-Date)).TotalMinutes, 0)
        if ($min -lt 0) { $min = 0 }
        return "（GitHub 按出口 IP 限流，匿名 60 次/小时，约 $($script:RateLimitReset.ToString('HH:mm')) 恢复，还剩 $min 分钟）"
    }
    return "（GitHub 按出口 IP 限流，匿名 60 次/小时，通常几分钟到一小时恢复）"
}

function Get-ApiHeaders {
    $headers = @{
        'User-Agent' = 'gh-dl-script'
        'Accept'     = 'application/vnd.github+json'
    }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "token $($env:GITHUB_TOKEN)" }
    return $headers
}

# 依次尝试「各镜像代理 → 直连」，限流时自动换源
function Invoke-GhApi {
    param([string]$PathAndQuery, [int]$TimeoutSec = 40)
    $headers = Get-ApiHeaders
    $base = "https://api.github.com/$PathAndQuery"
    $uris = @()
    foreach ($m in $mirrors) { $uris += "$m$base" }
    $uris += $base

    $errMsg = ''
    foreach ($uri in $uris) {
        try { return (Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec $TimeoutSec) }
        catch {
            $errMsg = $_.Exception.Message
            try {
                $resp = $_.Exception.Response
                if ($resp -and $resp.Headers) {
                    $rv = $resp.Headers['X-RateLimit-Reset']
                    if ($rv) { $script:RateLimitReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$rv).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss') }
                }
            } catch { }
        }
    }
    $script:LastApiError = $errMsg
    return $null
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

    $path = if ($ReleaseTag -eq 'latest') {
        "repos/$Repository/releases/latest"
    } else {
        "repos/$Repository/releases/tags/$ReleaseTag"
    }
    $rel = Invoke-GhApi -PathAndQuery $path

    # 2) latest 接口失败时退回版本列表第一条
    if (-not $rel -and $ReleaseTag -eq 'latest') {
        Say "  latest 接口不可用，改为查版本列表…"
        $all = Invoke-GhApi -PathAndQuery "repos/$Repository/releases?per_page=10"
        if ($all -and $all.Count -gt 0) { $rel = $all[0] }
    }

    if (-not $rel) {
        # 3) 全失败则用过期缓存兜底
        if (Test-Path -LiteralPath $cachePath) {
            Say "  GitHub API 不可用，改用旧缓存（版本可能不是最新）"
            Say "  原因: $($script:LastApiError)"
            return (Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json).release
        }
        if (Test-RateLimited $script:LastApiError) {
            Fail @"
GitHub API 被限流 $(Get-RateHint)
三个办法任选其一：
  1. 设置环境变量 GITHUB_TOKEN=<你的 token> 后重跑，配额提到 5000/小时；
  2. 等限流窗口重置后再试（上面已给出大概时间），或等本地缓存生效；
  3. 直接用 -Url 指定完整下载链接，或改用 -Clone，这两条路完全不依赖 API。
"@
        }
        Fail "获取版本信息失败: $($script:LastApiError)"
    }

    try {
        if (-not (Test-Path -LiteralPath $script:cacheDir)) { New-Item -ItemType Directory -Path $script:cacheDir -Force | Out-Null }
        @{ time = (Get-Date).ToString('s'); release = $rel } | ConvertTo-Json -Depth 12 -Compress |
            Set-Content -LiteralPath $cachePath -Encoding UTF8
    } catch { }

    return $rel
}

function Get-GhTagList {
    param([string]$Repository, [int]$Count = 10)
    Say "查询最近 $Count 个版本：$Repository"
    $all = Invoke-GhApi -PathAndQuery "repos/$Repository/releases?per_page=$Count"
    if (-not $all) {
        if (Test-RateLimited $script:LastApiError) { Fail "GitHub API 被限流 $(Get-RateHint)：$($script:LastApiError)" }
        Fail "获取版本列表失败: $($script:LastApiError)"
    }
    Say ''
    Say ("{0,-16} {1,-22} {2,6} {3,10}" -f '版本', '发布时间', '文件数', '总大小MB')
    Say ('-' * 62)
    foreach ($r in @($all)) {
        $total = 0
        foreach ($a in @($r.assets)) { $total += $a.size }
        Say ("{0,-16} {1,-22} {2,6} {3,10:N1}" -f $r.tag_name, $r.published_at, @($r.assets).Count, ($total / 1MB))
    }
    Say ''
    Say '下载指定版本：-Tag <上面的版本号> -Asset "*关键词*"'
    return
}

# ---------- 单源测速 ----------
function Measure-Speed {
    param([string]$Target, [int]$Seconds = 5)

    $tmp = [IO.Path]::GetTempFileName()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $raw = & $script:curl -s -L --ssl-no-revoke --max-time $Seconds -r 0-8388608 -o $tmp -w '%{http_code}|%{size_download}' $Target 2>$null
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
                if ($_.MBps -ge 0.01) {
                    Say ("  {0,-22} {1,7:N2} MB/s   {2,6:N2}s" -f $_.Name, $_.MBps, $_.Seconds)
                } else {
                    Say ("  {0,-22} {1,7:N0} KB/s   {2,6:N2}s   （文件太小，实际速度以正式下载为准）" -f $_.Name, ($_.Bytes / 1KB / $_.Seconds), $_.Seconds)
                }
            } else {
                Say ("  {0,-22} 不可用 (HTTP {1})" -f $_.Name, $_.Code)
            }
        }
    # 只要真的下了字节就算可用（小文件测速会被 MB 单位归零，不能因此判死）
    return (@($results | Where-Object { $_.Bytes -gt 0 } | Sort-Object MBps -Descending))
}

function Get-OrderedSources {
    param([string]$PlainUrl)
    $sources = Build-Sources -PlainUrl $PlainUrl

    if ($NoProbe) {
        foreach ($s in $sources) {
            $r = Measure-Speed -Target $s.Url -Seconds 3
            if ($r.Bytes -gt 0) { return @($r | Add-Member -NotePropertyName Name -NotePropertyValue $s.Name -PassThru) }
        }
        return @()
    }
    return (Probe-Sources -Sources $sources -Seconds $ProbeSeconds)
}

# ---------- 工具 ----------
function Get-CurlExe {
    $c = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $p = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    $g = Join-Path $env:ProgramFiles 'Git\mingw64\bin\curl.exe'
    if (Test-Path -LiteralPath $g) { return $g }
    Fail '未找到 curl.exe（Win10 1803 以上自带），请检查系统'
}
$script:curl = Get-CurlExe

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

function Get-GitExe {
    $c = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $p = Join-Path $env:ProgramFiles 'Git\cmd\git.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    Fail '未找到 git，请先安装 Git for Windows'
}

# 下载一个文件；失败自动换下一个源
function Invoke-DownloadOne {
    param(
        [string]$PlainUrl,
        [string]$FileName,
        [long]$ExpectedSize = 0,
        [string]$ExpectedSha = '',
        $Ordered
    )

    if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
    $dst = Join-Path $OutDir $FileName

    $sizeText = '大小未知'
    if ($ExpectedSize -gt 0) { $sizeText = "$([math]::Round($ExpectedSize/1MB,2)) MB" }
    Say ''
    Say "下载 $FileName（$sizeText）→ $dst"

    if ($Resume -and (Test-Path -LiteralPath $dst)) {
        $have = (Get-Item -LiteralPath $dst).Length
        if ($ExpectedSize -gt 0 -and $have -gt 0 -and $have -lt $ExpectedSize) {
            Say "  已有 $([math]::Round($have/1MB,2)) MB，断点续传"
        }
    }

    $ok = $false
    $sizeMismatch = $false
    foreach ($cand in $Ordered) {
        Say "  使用 $($cand.Name) …"
        $curlArgs = @('-L', '-sS', '--ssl-no-revoke', '--progress-bar', '--retry', '3', '--retry-delay', '2', '--connect-timeout', '20')
        if ($Resume -and (Test-Path -LiteralPath $dst) -and $ExpectedSize -gt 0) {
            $have = (Get-Item -LiteralPath $dst).Length
            if ($have -gt 0 -and $have -lt $ExpectedSize) { $curlArgs += @('-C', '-') }
        }
        $curlArgs += @('-o', $dst, $cand.Url)
        & $script:curl @curlArgs
        if ($LASTEXITCODE -ne 0) {
            Say "  该源失败(exit $LASTEXITCODE)，换下一个"
            # 续传失败时清掉半截文件，避免下一个源又在坏文件上续
            if ($Resume) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue }
            continue
        }

        $len = (Get-Item -LiteralPath $dst).Length
        if ($len -le 0) {
            Say "  下载到 0 字节，换下一个"
            continue
        }
        if ($ExpectedSize -gt 0 -and $len -ne $ExpectedSize) {
            # GitHub 的元数据并不总是准（实测同一仓库的 .sig 报 428 实际 440），
            # 所以这里不判死：先记一笔，让文件留着，交给后面的 -Strict 决定是否报错
            Warn "  大小与元数据不一致（本地 $len / 元数据 $ExpectedSize），保留文件"
            $sizeMismatch = $true
        }
        $ok = $true
        break
    }

    if (-not $ok) { return $false }

    $f = Get-Item -LiteralPath $dst
    $script:LastSizeMismatch = [bool]$sizeMismatch
    Say ''
    Say "完成: $($f.FullName)"
    Say "大小: $($f.Length) 字节 ($([math]::Round($f.Length/1MB,2)) MB)"
    if ($ExpectedSize -gt 0) {
        if ($f.Length -eq $ExpectedSize) { Say "大小校验: 通过（与 GitHub 元数据一致）" }
        else { Warn "大小校验: 不一致（以实际文件为准；加 -Strict 可把它当失败）" }
    }

    $hash = Get-Sha256 -Path $dst
    $digestGood = $false
    if ($ExpectedSha -and -not $NoVerify) {
        if ($hash -eq $ExpectedSha.ToUpper()) {
            Say "SHA256 校验: 通过（与 GitHub 发布的 digest 一致）"
            $digestGood = $true
        } else {
            Warn "SHA256 与 GitHub digest 不一致（官方 $ExpectedSha / 本地 $hash）"
            Warn "  可能是元数据过期，也可能是下载内容真的不对，请自行确认用途"
        }
    } else {
        Say "SHA256: $hash"
    }

    if ($Strict -and ($script:LastSizeMismatch -or ($ExpectedSha -and -not $NoVerify -and -not $digestGood))) {
        Warn "严格模式：校验未通过，按失败处理"
        return $false
    }
    return $true
}

# 用仓库压缩包（archive/HEAD.zip）做 5 秒吞吐测试：比 ls-remote 更能反映真实下载速度
# 用仓库压缩包（archive/HEAD.zip）做 5 秒吞吐测试，比 ls-remote 更能反映真实下载速度
function Measure-GitSource {
    param([string]$PlainUrl, [int]$TimeoutSec = 5)

    $base = $PlainUrl -replace '\.git$', ''
    $zipUrl = "$base/archive/HEAD.zip"
    $curl = if ($script:curl) { $script:curl } else { 'curl.exe' }

    $cands = @()
    if ($base -match '^https://github\.com/') {
        foreach ($m in $mirrors) {
            $cands += [pscustomobject]@{ Label = $m.TrimEnd('/'); ZipUrl = "$m$zipUrl" }
        }
    }
    $cands += [pscustomobject]@{ Label = '直连 github.com'; ZipUrl = $zipUrl }

    $tmp = Join-Path $env:TEMP ("ghdl-spd-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $jobs = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($c in $cands) {
        $i++
        $out = Join-Path $tmp "o$i.txt"
        try {
            # 注意：这里必须用单字符串形式的 ArgumentList，数组形式下 -o 会失效、整个仓库会灌进标准输出
            $p = Start-Process -FilePath $curl -PassThru -WindowStyle Hidden -RedirectStandardOutput $out `
                -ArgumentList ('-s -o NUL --max-time ' + $TimeoutSec + ' --ssl-no-revoke -w "%{size_download} %{time_total} %{speed_download}" ' + $c.ZipUrl)
            [void]$jobs.Add([pscustomobject]@{ Label = $c.Label; Proc = $p; Out = $out })
        } catch { }
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSec + 4)
    while ((Get-Date) -lt $deadline) {
        if (@($jobs | Where-Object { -not $_.Proc.HasExited }).Count -eq 0) { break }
        Start-Sleep -Milliseconds 150
    }

    $res = @()
    foreach ($jb in $jobs) {
        if (-not $jb.Proc.HasExited) { try { $jb.Proc.Kill() } catch { } }
        $bytes = 0.0; $sec = 0.0; $spd = 0.0
        try {
            $txt = Get-Content -LiteralPath $jb.Out -Raw -ErrorAction SilentlyContinue
            if ($txt -match '([\d.]+)\s+([\d.]+)\s+([\d.]+)') {
                $bytes = [double]$Matches[1]; $sec = [double]$Matches[2]; $spd = [double]$Matches[3]
            }
        } catch { }
        if ($bytes -gt 0) {
            $kbps = [math]::Round($spd / 1KB, 0)
            $cloneUrl = if ($jb.Label -eq '直连 github.com') { $PlainUrl } else { "$($jb.Label)/$PlainUrl" }
            $res += [pscustomobject]@{
                Label = $jb.Label; KbPerSec = $kbps; GotKB = [math]::Round($bytes / 1KB, 0); Url = $cloneUrl
            }
        }
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue

    # 低于 50 KB/s 视为不可用（gh-proxy.com 就常卡在这个水平）；全都不行时全留下交给后续兜底
    $fast = @($res | Where-Object { $_.KbPerSec -ge 50 } | Sort-Object KbPerSec -Descending)
    if ($fast.Count -gt 0) { return $fast }
    return @($res | Sort-Object KbPerSec -Descending)
}

# ---------- 克隆 ----------
function Invoke-Clone {
    param([string]$Spec, [string]$Mode = 'mirror')

    $s = $Spec.Trim()
    if ($s -match '^[\w\.\-]+/[\w\.\-]+$') { $s = "https://github.com/$s" }
    if ($s -notmatch '^(https?://|git@)') { Fail "仓库地址格式不对：$Spec" }

    $plain = $s.TrimEnd('/')
    if ($plain -match '^https://github\.com/(.+)$' -and -not $plain.EndsWith('.git')) { $plain += '.git' }

    $url = $plain
    if ($Mode -eq 'mirror') {
        if ($plain -match '^https://github\.com/(.+)$') {
            Say "克隆源测速中（各镜像与直连并行下载仓库压缩包，各 5 秒）…"
            $probe = @(Measure-GitSource -PlainUrl $plain)
            if ($probe.Count -eq 0) {
                Warn "所有源都没响应，先用第一个镜像试"
                $url = "$($mirrors[0])$plain"
            } else {
                foreach ($b in $probe) { Say ("  {0,-34} {1,7} KB/s（5 秒内测 {2} KB）" -f $b.Label, $b.KbPerSec, $b.GotKB) }
                $url = $probe[0].Url
                Say ("  选中最快：{0}" -f $probe[0].Label)
            }
        }
        else { Warn "该地址不是 github.com，无法走镜像，改为直连"; $url = $plain }
    }

    $repoName = ($s.TrimEnd('/') -split '/')[-1] -replace '\.git$', ''
    if (-not (Test-Path -LiteralPath $CloneDir)) { New-Item -ItemType Directory -Path $CloneDir -Force | Out-Null }
    $dest = Join-Path $CloneDir $repoName

    if (Test-Path -LiteralPath $dest) {
        $empty = -not (Get-ChildItem -LiteralPath $dest -Force -ErrorAction SilentlyContinue)
        if (-not $empty) { Fail "目标已存在且非空：$dest" }
    }

    $git = Get-GitExe
    $argList = @('clone', '--progress')
    if (-not $NoShallow) { $argList += @('--depth', "$Depth") }
    if ($Branch) { $argList += @('-b', $Branch) }
    if ($Recurse) { $argList += '--recurse-submodules' }
    $argList += @($url, $dest)

    Say ''
    Say "克隆 → $dest"
    Say "  源: $url"
    & $git @argList
    $code = $LASTEXITCODE

    if ($code -ne 0 -and $Mode -eq 'mirror') {
        Warn "镜像克隆失败（exit $code），回退直连重试"
        Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
        return (Invoke-Clone -Spec $Spec -Mode 'direct')
    }
    if ($code -ne 0) { Fail "克隆失败（exit $code）" }

    $head = (& $git -C $dest rev-parse --short HEAD 2>$null)
    Say ''
    Say "完成: $dest"
    Say "HEAD: $head"
    return
}

# ---------- 入口 ----------
if ($Clone) { $Clone = ConvertTo-RepoSlug $Clone }
if ($Repo)  { $Repo  = ConvertTo-RepoSlug $Repo }

if ($Clone) {
    Invoke-Clone -Spec $Clone -Mode 'mirror'
    exit 0
}

if (-not $Url -and -not $Repo) { Fail '请提供 -Repo owner/name、-Url "https://github.com/..." 或 -Clone owner/repo' }
if (-not $Url -and -not $File -and -not $Asset -and -not $List -and -not $ListTags) {
    Fail '请用 -Asset 指定要下载的文件（支持通配符）、-File 指定单个文件，或加 -List / -ListTags 先看有哪些'
}

# 1) 版本列表
if ($ListTags) {
    Get-GhTagList -Repository $Repo
    exit 0
}

# 2) 仓库单文件（raw）
if ($File -and -not $Url) {
    $relPath = $File.TrimStart('/', '.')
    $plain = "https://raw.githubusercontent.com/$Repo/$Ref/$relPath"
    $fileName = Split-Path -Leaf $relPath
    Say "下载仓库文件: $Repo@$Ref / $relPath"

    $ordered = Get-OrderedSources -PlainUrl $plain
    if (-not $ordered -or $ordered.Count -eq 0) { Fail '所有下载源都不可用，检查网络或 mirrors.txt' }
    if ($ProbeOnly) { Say ''; Say "最快: $($ordered[0].Name)  $($ordered[0].MBps) MB/s"; exit 0 }

    if (-not (Invoke-DownloadOne -PlainUrl $plain -FileName $fileName -Ordered $ordered)) {
        Fail '下载失败，所有源均未成功'
    }
    exit 0
}

# 3) Release 资产
$assetInfo = $null
$matched = @()

if ($Repo) {
    Say "查询版本信息: $Repo @ $Tag"
    $rel = Get-GhRelease -Repository $Repo -ReleaseTag $Tag
    Say "  版本: $($rel.tag_name)  (发布 $($rel.published_at))"

    if ($List) {
        Say ''
        Say ("{0,-52} {1,10} {2,10}" -f '文件名', '大小（MB）', '下载数')
        Say ('-' * 76)
        foreach ($a in $rel.assets) {
            Say ("{0,-52} {1,9:N2} {2,10}" -f $a.name, ($a.size / 1MB), $a.download_count)
        }
        Say ''
        Say "共 $($rel.assets.Count) 个文件。用 -Asset 加通配符挑选，例如 -Asset '*x64*.exe'"
        exit 0
    }

    $patterns = $Asset
    if (-not $patterns) { Fail '未指定 -Asset' }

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
            $matched += $a
        }
    }

    if (@($matched).Count -eq 0) { Fail "没有文件名匹配 $($patterns -join ', ')，先跑一次 -List 看看" }
    if (@($matched).Count -gt 1 -and -not $All) {
        Say "匹配到 $(@($matched).Count) 个文件，取第一个（要全下请加 -All）："
        foreach ($m in $matched) { Say "  - $($m.name)" }
        $matched = @($matched[0])
    }
    $assetInfo = $matched[0]
    $Url = $assetInfo.browser_download_url
    if (@($matched).Count -gt 1) {
        $sumSize = 0
        foreach ($m in $matched) { $sumSize += $m.size }
        Say "  目标文件：$(@($matched).Count) 个，合计 $([math]::Round($sumSize/1MB,2)) MB"
        foreach ($m in $matched) { Say "    - $($m.name)  ($([math]::Round($m.size/1MB,2)) MB)" }
    } else {
        Say "  目标文件: $($assetInfo.name)  ($([math]::Round($assetInfo.size/1MB,2)) MB)"
    }
}

# 4) 直接链接（或已由上面推导出的链接）
if (-not $assetInfo) {
    $assetInfo = $null
    $Url = $Url
}

$plainUrl = if ($assetInfo) { $assetInfo.browser_download_url } else { $Url }
$ordered = Get-OrderedSources -PlainUrl $plainUrl
if (-not $ordered -or $ordered.Count -eq 0) { Fail '所有下载源都不可用，检查网络或 mirrors.txt' }
if ($ProbeOnly) { Say ''; Say "最快: $($ordered[0].Name)  $($ordered[0].MBps) MB/s"; exit 0 }

$failCount = 0
foreach ($a in @($matched)) {
    if (-not $a) { continue }
    $sha = ''
    if ($a.digest -and $a.digest -match 'sha256:([0-9a-fA-F]+)') { $sha = $Matches[1] }
    if (-not (Invoke-DownloadOne -PlainUrl $a.browser_download_url -FileName $a.name -ExpectedSize $a.size -ExpectedSha $sha -Ordered $ordered)) {
        $failCount++
    }
}

# 没有 assetInfo（-Url 直接给链接）
if (@($matched).Count -eq 0) {
    $fileName = [IO.Path]::GetFileName(([uri]$Url).AbsolutePath)
    if (-not (Invoke-DownloadOne -PlainUrl $Url -FileName $fileName -Ordered $ordered)) { $failCount++ }
}

if ($failCount -gt 0) { Fail "$failCount 个文件下载失败" }
