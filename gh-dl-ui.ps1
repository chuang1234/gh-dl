<#
gh-dl-ui.ps1 — GitHub 下载器（图形界面版）
功能：Release 文件下载（多镜像自动测速） + 仓库克隆（镜像加速）

用法：双击 gh-dl-ui.bat，或 pwsh -File gh-dl-ui.ps1
参数：-AutoTest  仅用于自检，自动跑一遍列表→测速→下载
#>
[CmdletBinding()]
param([switch]$AutoTest, [switch]$NoShow, [string]$AutoClone, [switch]$AutoQuit,
      [string]$AutoFile, [switch]$AutoVersions, [switch]$AutoBatch, [string]$AutoCloneSparse, [switch]$AutoGitAccel)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 的默认 TLS 版本可能不足，显式指定 1.2；PS7 下设置同样无害
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:Version = '2.4.9'
$script:ProxyParam = @{}   # 空哈希占位：Invoke-RestMethod 用 @pp，代理功能已移除
$script:MirrorFile = Join-Path $scriptDir 'mirrors.txt'
$script:CacheDir = Join-Path $scriptDir '.cache'
$script:LogFile = Join-Path $scriptDir 'gh-dl-ui.log'
try { Remove-Item -LiteralPath $script:LogFile -Force -ErrorAction SilentlyContinue } catch { }
# ============ 镜像源配置 ============
# mirrors.txt        内置镜像（程序不改写，界面上只能启用 / 停用）
# mirrors-user.txt   自己新增的镜像（可删除）
# mirrors-off.txt    被停用的镜像地址（内置与自定义的都记在这里）
$script:UserMirrorFile = Join-Path $scriptDir 'mirrors-user.txt'
$script:OffMirrorFile = Join-Path $scriptDir 'mirrors-off.txt'
$script:SettingsFile = Join-Path $scriptDir 'gh-dl-settings.txt'
# ============ 界面设置（记住上次输入） ============
# gh-dl-settings.txt   key=value，脚本同目录；删掉它就恢复默认

function Read-Settings {
    $h = @{}
    if (-not (Test-Path -LiteralPath $script:SettingsFile)) { return $h }
    foreach ($ln in @(Get-Content -LiteralPath $script:SettingsFile -Encoding UTF8)) {
        $s = "$ln".Trim()
        if (-not $s -or $s.StartsWith('#')) { continue }
        $i = $s.IndexOf('=')
        if ($i -le 0) { continue }
        $h[$s.Substring(0, $i).Trim()] = $s.Substring($i + 1)
    }
    return $h
}

function Write-Settings {
    param($Map)
    $order = @('repo', 'tag', 'asset', 'outdir', 'probe', 'onlyThisOs',
        'fileRepo', 'fileRef', 'filePath', 'fileOut',
        'cloneUrl', 'branch', 'cloneDir', 'depth', 'shallow', 'recurse', 'accel', 'sparse', 'sparsePath')
    $lines = @('# gh-dl 界面设置，删掉本文件即恢复默认')
    foreach ($k in $order) {
        if ($Map.ContainsKey($k)) { $lines += ("{0}={1}" -f $k, $Map[$k]) }
    }
    try { [IO.File]::WriteAllText($script:SettingsFile, ($lines -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($true))) } catch { }
}

function Save-UiSettings {
    $m = @{}
    try {
        $m['repo'] = $script:txtRepo.Text.Trim()
        $m['tag'] = $script:txtTag.Text.Trim()
        $m['asset'] = $script:txtAsset.Text.Trim()
        $m['outdir'] = $script:txtOutDir.Text.Trim()
        $m['probe'] = $script:txtProbe.Text.Trim()
        $m['onlyThisOs'] = if ($script:chkOnlyOs.IsChecked) { '1' } else { '0' }
        $m['fileRepo'] = $script:txtFileRepo.Text.Trim()
        $m['fileRef'] = $script:txtFileRef.Text.Trim()
        $m['filePath'] = $script:txtFilePath.Text.Trim()
        $m['fileOut'] = $script:txtFileOut.Text.Trim()
        $m['cloneUrl'] = $script:txtCloneUrl.Text.Trim()
        $m['branch'] = $script:txtBranch.Text.Trim()
        $m['cloneDir'] = $script:txtCloneDir.Text.Trim()
        $m['depth'] = $script:txtDepth.Text.Trim()
        $m['shallow'] = if ($script:chkShallow.IsChecked) { '1' } else { '0' }
        $m['recurse'] = if ($script:chkRecurse.IsChecked) { '1' } else { '0' }
        $m['accel'] = "$($script:cmbAccel.SelectedIndex)"
        $m['sparse'] = if ($script:chkSparse.IsChecked) { '1' } else { '0' }
        $m['sparsePath'] = $script:txtSparsePath.Text.Trim()
    } catch { return }
    Write-Settings $m
}

# 按文件名猜目标系统：win / mac / linux / any
function Get-AssetPlatform {
    param([string]$Name)
    $n = "$Name".ToLowerInvariant()
    # 先剥掉校验/说明后缀，避免 rpm.sig 这类被当成通用文件
    $n = $n -replace '\.(sig|asc|sha256|sha512|sha1|md5|sha256sum|txt)$', ''
    if ($n -match '(apple[-_]?darwin|macos|osx|universal2|\.dmg$|\.pkg$|\.app$|\.app\.tar\.gz$)') { return 'mac' }
    if ($n -match '(linux|musl|\.rpm$|\.deb$|\.appimage$|\.snap$|\.flatpak$|freebsd|android|\.apk$)') { return 'linux' }
    if ($n -match '(windows|win32|win64|\.exe$|\.msi$|\.msix$|\.appx$|\.msi\.sha)') { return 'win' }
    return 'any'
}

# 刷新「文件列表」：按当前过滤条件重填，并尽量保留原来的选中项
function Update-AssetList {
    param([switch]$KeepSelection)
    $prevName = $null
    if ($KeepSelection -and $script:lstAssets.SelectedIndex -ge 0 -and $script:lstAssets.SelectedIndex -lt $script:ShownAssets.Count) {
        $prevName = $script:ShownAssets[$script:lstAssets.SelectedIndex].name
    }

    $only = $true
    try { if (-not $script:chkOnlyOs.IsChecked) { $only = $false } } catch { }

    $shown = New-Object System.Collections.ArrayList
    $hidden = 0
    foreach ($a in $script:Assets) {
        if ($only) {
            $p = Get-AssetPlatform $a.name
            if ($p -ne 'win' -and $p -ne 'any') { $hidden++; continue }
        }
        [void]$shown.Add($a)
    }
    $script:ShownAssets = @($shown)

    $script:SuppressAssetSel = $true
    try {
        $script:lstAssets.Items.Clear()
        foreach ($a in $script:ShownAssets) {
            [void]$script:lstAssets.Items.Add(("{0,-54} {1,8:N2} MB" -f $a.name, ($a.size / 1MB)))
        }
        $target = -1
        if ($prevName) {
            for ($i = 0; $i -lt $script:ShownAssets.Count; $i++) {
                if ($script:ShownAssets[$i].name -eq $prevName) { $target = $i; break }
            }
        }
        if ($target -lt 0) {
            $pat = $script:txtAsset.Text.Trim()
            if ($pat) {
                for ($i = 0; $i -lt $script:ShownAssets.Count; $i++) {
                    if ($script:ShownAssets[$i].name -like $pat) { $target = $i; break }
                }
            }
        }
        if ($target -lt 0 -and $script:ShownAssets.Count -gt 0) { $target = 0 }
        if ($target -ge 0) {
            $script:lstAssets.SelectedIndex = $target
            try { $script:lstAssets.ScrollIntoView($script:lstAssets.SelectedItem) } catch { }
        }
    } finally {
        $script:SuppressAssetSel = $false
    }
    return [pscustomobject]@{ Shown = $script:ShownAssets.Count; Hidden = $hidden }
}

function Normalize-MirrorUrl {
    param([string]$Url)
    $u = "$Url".Trim()
    if (-not $u) { return '' }
    if ($u -notmatch '^https?://\S+$') { return '' }
    return ($u.TrimEnd('/') + '/')
}

function Read-UrlFile {
    param([string]$Path)
    $out = @()
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    foreach ($ln in @(Get-Content -LiteralPath $Path -Encoding UTF8)) {
        $s = $ln.Trim()
        if (-not $s -or $s.StartsWith('#')) { continue }
        $n = Normalize-MirrorUrl $s
        if ($n) { $out += $n }
    }
    return @($out)
}

function Save-UrlFile {
    param([string]$Path, [string]$Header, $Urls)
    $lines = @($Header)
    foreach ($u in @($Urls)) { $lines += $u }
    [IO.File]::WriteAllText($Path, ($lines -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($true)))
}

function Get-MirrorConfig {
    $builtin = Read-UrlFile $script:MirrorFile
    if (-not $builtin) { $builtin = @('https://gh-proxy.com/', 'https://ghfast.top/', 'https://ghproxy.net/') }
    $custom = Read-UrlFile $script:UserMirrorFile
    $off = Read-UrlFile $script:OffMirrorFile

    $rows = @(); $seen = @{}
    foreach ($u in $builtin) {
        if ($seen.ContainsKey($u)) { continue }
        $seen[$u] = 1
        $rows += [pscustomobject]@{ Url = $u; Kind = '内置'; Enabled = ($off -notcontains $u) }
    }
    foreach ($u in $custom) {
        if ($seen.ContainsKey($u)) { continue }
        $seen[$u] = 1
        $rows += [pscustomobject]@{ Url = $u; Kind = '自定义'; Enabled = ($off -notcontains $u) }
    }
    return @($rows)
}

function Set-MirrorEnabled {
    param([string]$Url, [bool]$Enabled)
    $Url = Normalize-MirrorUrl $Url
    if (-not $Url) { return }
    $off = @(Read-UrlFile $script:OffMirrorFile)
    if ($Enabled) { $off = @($off | Where-Object { $_ -ne $Url }) }
    elseif ($off -notcontains $Url) { $off += $Url }
    Save-UrlFile -Path $script:OffMirrorFile -Header '# gh-dl 被停用的镜像（界面上勾掉即写这里，重新勾上会自动移除）' -Urls $off
}

function Add-CustomMirror {
    param([string]$Url)
    $n = Normalize-MirrorUrl $Url
    if (-not $n) { return '地址应以 http:// 或 https:// 开头，例如 https://ghproxy.net/' }
    $list = @(Read-UrlFile $script:UserMirrorFile)
    if ($list -contains $n) { return '这个镜像已经在列表里了' }
    $builtin = @(Read-UrlFile $script:MirrorFile)
    if ($builtin -contains $n) { return '这是内置镜像，不用重复添加（可在上方勾选启用）' }
    $list += $n
    Save-UrlFile -Path $script:UserMirrorFile -Header '# gh-dl 自定义镜像，一行一个地址；删掉对应行即移除' -Urls $list
    return ''
}

function Remove-CustomMirror {
    param([string]$Url)
    $Url = Normalize-MirrorUrl $Url
    if (-not $Url) { return }
    $list = @(Read-UrlFile $script:UserMirrorFile)
    $list = @($list | Where-Object { $_ -ne $Url })
    Save-UrlFile -Path $script:UserMirrorFile -Header '# gh-dl 自定义镜像，一行一个地址；删掉对应行即移除' -Urls $list
    $off = @(Read-UrlFile $script:OffMirrorFile)
    $off = @($off | Where-Object { $_ -ne $Url })
    Save-UrlFile -Path $script:OffMirrorFile -Header '# gh-dl 被停用的镜像（界面上勾掉即写这里，重新勾上会自动移除）' -Urls $off
}

# 单实例：重复双击时只让第一个窗口起来，避免开出多个一模一样的界面
if (-not ($AutoTest -or $AutoClone -or $AutoFile -or $AutoVersions -or $AutoBatch -or $AutoCloneSparse -or $AutoGitAccel)) {
    try {
        $script:SingleMutex = New-Object System.Threading.Mutex($false, 'Local\gh-dl-ui-single')
        if (-not $script:SingleMutex.WaitOne(0)) {
            # 已经有一个实例在跑：把它的窗口拉到前台，而不是静默退出（否则用户会以为“点了没反应”）
            $activated = $false
            try {
                if (-not ('GhDlWin' -as [type])) {
                    Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class GhDlWin {
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  public static IntPtr Find() {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr p) {
      if (!IsWindowVisible(h)) return true;
      StringBuilder sb = new StringBuilder(512);
      GetWindowText(h, sb, 512);
      if (sb.ToString().StartsWith("GitHub 下载器")) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  public static bool Activate() {
    IntPtr h = Find();
    if (h == IntPtr.Zero) return false;
    ShowWindow(h, 9);   // SW_RESTORE
    ShowWindow(h, 5);   // SW_SHOW
    SetForegroundWindow(h);   // 前台权限常被系统拒绝，失败也算唤醒成功
    return true;
  }
}
"@
                }
                $activated = [GhDlWin]::Activate()
            } catch { }
            if (-not $activated) {
                try {
                    $ws = New-Object -ComObject WScript.Shell
                    [void]$ws.Popup("gh-dl 已经有一个实例在运行，但找不到它的窗口。`n请在任务管理器里结束 powershell.exe 后再启动。", 8, "gh-dl", 48)
                } catch { }
            }
            exit 0
        }
    } catch { }
}

# ============ 基础逻辑 ============
function Get-MirrorList {
    return @(Get-MirrorConfig | Where-Object { $_.Enabled } | ForEach-Object { $_.Url })
}

function Get-GhRelease {
    param([string]$Repository, [string]$Tag, [int]$CacheMinutes = 30, [switch]$NoCache)

    $key = ($Repository + '_' + $Tag) -replace '[^\w\.\-]', '_'
    $cachePath = Join-Path $script:CacheDir "$key.json"

    if (-not $NoCache -and (Test-Path -LiteralPath $cachePath)) {
        try {
            $c = Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if (((Get-Date) - [datetime]$c.time).TotalMinutes -lt $CacheMinutes) {
                Log "  （命中本地缓存，未调用 GitHub API）"
                return $c.release
            }
        } catch { }
    }

    $headers = @{ 'User-Agent' = 'gh-dl-ui'; 'Accept' = 'application/vnd.github+json' }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "token $($env:GITHUB_TOKEN)" }
    $mirrors = Get-MirrorList

    $base = if ($Tag -eq 'latest') { "https://api.github.com/repos/$Repository/releases/latest" }
            else { "https://api.github.com/repos/$Repository/releases/tags/$Tag" }
    # 镜像优先、直连兜底：国内直连 api.github.com 经常要卡很久才超时
    $uris = @()
    foreach ($m in $mirrors) { $uris += "$m$base" }
    $uris += $base

    $rel = $null; $err = ''
    $pp = $script:ProxyParam
    foreach ($u in $uris) {
        try { $rel = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20 @pp; break }
        catch {
            $err = $_.Exception.Message
            try {
                $resp = $_.Exception.Response
                if ($resp -and $resp.Headers) {
                    $rv = $resp.Headers['X-RateLimit-Reset']
                    if ($rv) { $script:RateLimitReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$rv).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss') }
                }
            } catch { }
        }
    }

    if (-not $rel -and $Tag -eq 'latest') {
        $base2 = "https://api.github.com/repos/$Repository/releases?per_page=10"
        $uris2 = @()
        foreach ($m in $mirrors) { $uris2 += "$m$base2" }
        $uris2 += $base2
        $pp = $script:ProxyParam
        foreach ($u in $uris2) {
            try {
                $all = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20 @pp
                if ($all -and $all.Count -gt 0) { $rel = $all[0]; break }
            } catch { $err = $_.Exception.Message }
        }
    }

    if (-not $rel) {
        if (Test-Path -LiteralPath $cachePath) {
            Log "  GitHub API 不可用，改用旧缓存"
            return (Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json).release
        }
        if (Test-RateLimited $err) {
            throw "$(Get-RateHint)。可设置环境变量 GITHUB_TOKEN 提额（5000 次/小时），或改用「克隆仓库」页；克隆不限流。"
        }
        throw "获取版本信息失败：$err"
    }

    try {
        if (-not (Test-Path -LiteralPath $script:CacheDir)) { New-Item -ItemType Directory -Path $script:CacheDir -Force | Out-Null }
        @{ time = (Get-Date).ToString('s'); release = $rel } | ConvertTo-Json -Depth 12 -Compress |
            Set-Content -LiteralPath $cachePath -Encoding UTF8
    } catch { }
    return $rel
}

function Get-CurlExe {
    $c = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $p = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    $g = Join-Path $env:ProgramFiles 'Git\mingw64\bin\curl.exe'
    if (Test-Path -LiteralPath $g) { return $g }
    throw '未找到 curl.exe（Win10 1803 以上自带），请检查系统'
}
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

function ConvertTo-GitUrl {
    param([string]$Input_, [string]$Mode)
    $s = $Input_.Trim()
    if ($s -match '^[\w\.\-]+/[\w\.\-]+$') { $s = "https://github.com/$s" }
    if ($s -notmatch '^(https?://|git@)') { throw "仓库地址格式不对：$Input_" }
    if ($Mode -eq 'direct') { return $s }
    # 镜像只对 https://github.com/... 生效
    if ($s -match '^https://github\.com/(.+)$') {
        $plain = $s.TrimEnd('/')
        $mirror = @(Get-MirrorList)[0]
        if (-not $plain.EndsWith('.git')) { $plain += '.git' }
        return "$mirror$plain"
    }
    return $s
}

# ---------- 仓库串规范化 / 限流识别 ----------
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
        return "GitHub API 匿名限流（每出口 IP 每小时 60 次）已用尽，约 $($script:RateLimitReset.ToString('HH:mm')) 恢复（还剩 $min 分钟）"
    }
    return "GitHub API 匿名限流（每出口 IP 每小时 60 次）已用尽，通常几分钟到一小时恢复"
}

# ============ 界面 ============
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GitHub 下载器 · gh-dl v2.4.9" Height="868" Width="1010"
        WindowStartupLocation="CenterScreen" Background="#EEF2F8"
        FontFamily="Microsoft YaHei UI" FontSize="13" MinWidth="880" MinHeight="640">
  <Window.Resources>
    <SolidColorBrush x:Key="Accent" Color="#2C6BEC"/>
    <SolidColorBrush x:Key="Ink" Color="#1D2430"/>
    <SolidColorBrush x:Key="Muted" Color="#6B7484"/>
    <SolidColorBrush x:Key="Line" Color="#E1E7F0"/>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="White"/>
      <Setter Property="CornerRadius" Value="14"/>
      <Setter Property="BorderBrush" Value="#E3E8F1"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Effect">
        <Setter.Value>
          <DropShadowEffect BlurRadius="22" ShadowDepth="2" Direction="270" Opacity="0.09" Color="#0F172A"/>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="#26303F"/>
      <Setter Property="Background" Value="#F3F6FB"/>
      <Setter Property="BorderBrush" Value="#DDE4EF"/>
      <Setter Property="Padding" Value="15,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="SnapsToDevicePixels" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" CornerRadius="9" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                Margin="{TemplateBinding Padding}" RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#E9EFF9"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#DBE5F5"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.42"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#2C6BEC"/>
      <Setter Property="BorderBrush" Value="#2C6BEC"/>
      <Setter Property="Padding" Value="19,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="SnapsToDevicePixels" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" CornerRadius="9" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
              <Border.Effect>
                <DropShadowEffect BlurRadius="12" ShadowDepth="2" Direction="270" Opacity="0.28" Color="#2C6BEC"/>
              </Border.Effect>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                Margin="{TemplateBinding Padding}" RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1F58D2"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1A4CBB"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.45"/>
                <Setter TargetName="bd" Property="Effect" Value="{x:Null}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="Button" BasedOn="{StaticResource Btn}"/>

    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#FBFCFE"/>
      <Setter Property="BorderBrush" Value="#DDE4EF"/>
      <Setter Property="Foreground" Value="#1D2430"/>
      <Setter Property="Padding" Value="9,3"/>
      <Setter Property="CaretBrush" Value="#2C6BEC"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="bd" CornerRadius="8" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"
                            VerticalAlignment="Stretch" Focusable="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#C6D5EC"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#2C6BEC"/>
                <Setter TargetName="bd" Property="Background" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.6"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#26303F"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="box" Width="17" Height="17" CornerRadius="5" VerticalAlignment="Center"
                      Background="#FBFCFE" BorderBrush="#C9D4E4" BorderThickness="1">
                <Path x:Name="tick" Data="M0,4.5 L3.6,8 L9,1.6" Stroke="White" StrokeThickness="2"
                      HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#2C6BEC"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="Background" Value="#2C6BEC"/>
                <Setter TargetName="box" Property="BorderBrush" Value="#2C6BEC"/>
                <Setter TargetName="tick" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="box" Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBoxItem">
      <Setter Property="Padding" Value="10,7"/>
      <Setter Property="Foreground" Value="#1D2430"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="bd" CornerRadius="6" Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsHighlighted" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#EEF3FD"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#E4EDFD"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="#1D2430"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="SnapsToDevicePixels" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton x:Name="ToggleButton" Focusable="False" ClickMode="Press"
                            IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border x:Name="bd" CornerRadius="8" Background="#FBFCFE" BorderBrush="#DDE4EF" BorderThickness="1">
                      <Path x:Name="arrow" Data="M0,0 L4.5,4.5 L9,0" Stroke="#8A93A3" StrokeThickness="1.4"
                            HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
                    </Border>
                    <ControlTemplate.Triggers>
                      <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="bd" Property="BorderBrush" Value="#C6D5EC"/>
                      </Trigger>
                      <Trigger Property="IsChecked" Value="True">
                        <Setter TargetName="bd" Property="BorderBrush" Value="#2C6BEC"/>
                      </Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter x:Name="ContentSite" IsHitTestVisible="False" Margin="12,0,30,0"
                                VerticalAlignment="Center" HorizontalAlignment="Left"
                                Content="{TemplateBinding SelectionBoxItem}"
                                ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"/>
              <TextBox x:Name="PART_EditableTextBox" Visibility="Hidden" Style="{x:Null}"
                       Margin="10,0,30,0" VerticalAlignment="Center"
                       Background="Transparent" BorderThickness="0" Padding="0" Focusable="True"/>
              <Popup x:Name="PART_Popup" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}"
                     AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
                <Border Background="White" CornerRadius="8" Margin="0,4,0,0" BorderBrush="#DDE4EF" BorderThickness="1"
                        MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}"
                        MaxHeight="{TemplateBinding MaxDropDownHeight}">
                  <Border.Effect>
                    <DropShadowEffect BlurRadius="16" ShadowDepth="2" Direction="270" Opacity="0.14" Color="#0F172A"/>
                  </Border.Effect>
                  <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="4">
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsEditable" Value="True">
                <Setter TargetName="ContentSite" Property="Visibility" Value="Hidden"/>
                <Setter TargetName="PART_EditableTextBox" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="HasItems" Value="False">
                <Setter TargetName="PART_Popup" Property="IsOpen" Value="False"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Bar" TargetType="ProgressBar">
      <Setter Property="Height" Value="8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid x:Name="PART_Track">
              <Border Background="#E4EAF4" CornerRadius="4"/>
              <Border x:Name="PART_Indicator" Background="#2C6BEC" CornerRadius="4" HorizontalAlignment="Left"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ListBox">
      <Setter Property="Background" Value="#FBFCFE"/>
      <Setter Property="BorderBrush" Value="#DDE4EF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="4"/>
    </Style>

    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#5A6373"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="bd" CornerRadius="10" Padding="16,9" Margin="0,0,4,0" Background="Transparent">
              <ContentPresenter x:Name="cp" ContentSource="Header" VerticalAlignment="Center"
                                TextElement.Foreground="{TemplateBinding Foreground}" TextElement.FontWeight="SemiBold"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#F2F6FD"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#E9F0FE"/>
                <Setter TargetName="cp" Property="TextElement.Foreground" Value="#1F58D2"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TabControl">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabControl">
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <TabPanel Grid.Row="0" IsItemsHost="True" Margin="8,6,0,10" Background="Transparent"/>
              <ContentPresenter Grid.Row="1" ContentSource="SelectedContent"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="16,14,16,16">
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="12"/>
      <RowDefinition Height="280"/>
    </Grid.RowDefinitions>

    <Border Grid.Row="0" Style="{StaticResource Card}">
      <TabControl x:Name="tabs">
        <TabItem Header="克隆仓库">
          <Grid Margin="18,8,18,14">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="86"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*" MinHeight="32"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库地址" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtCloneUrl" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,8"
                     Text="l0ng-ai/openidea"/>
            <TextBlock Grid.Row="1" Grid.Column="1" Text="支持 owner/repo，或完整 https 地址" Foreground="#8A93A3" Margin="2,0,0,8" FontSize="12"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="分支" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <ComboBox x:Name="txtBranch" Grid.Row="2" Grid.Column="1" Margin="0,0,8,8" IsEditable="True"
                      ToolTip="留空 = 用仓库默认分支（一般是 main）；点右侧「查询分支」拉远程分支列表再挑"/>
            <Button x:Name="btnBranches" Grid.Row="2" Grid.Column="2" Content="查询分支" Width="84" Margin="0,0,0,8"
                    ToolTip="列出该仓库的远程分支，挑一个填进左边的框"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="克隆到" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtCloneDir" Grid.Row="3" Grid.Column="1" Margin="0,0,0,8"/>
            <Button x:Name="btnPickClone" Grid.Row="3" Grid.Column="2" Content="浏览" Margin="8,0,0,8"/>

            <StackPanel Grid.Row="4" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,2,0,12">
              <CheckBox x:Name="chkShallow" Content="浅克隆" VerticalAlignment="Center" IsChecked="True"/>
              <TextBox x:Name="txtDepth" Width="54" Margin="10,0,6,0" Text="1"/>
              <TextBlock Text="层" VerticalAlignment="Center" Foreground="#3C4658"/>
              <CheckBox x:Name="chkRecurse" Content="包含子模块" VerticalAlignment="Center" Margin="22,0,0,0"/>
            </StackPanel>

            <StackPanel Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,12">
              <TextBlock Text="加速方式" VerticalAlignment="Center" Foreground="#3C4658"/>
              <ComboBox x:Name="cmbAccel" Width="240" Margin="10,0,0,0">
                <ComboBoxItem Content="镜像加速（推荐）" IsSelected="True"/>
                <ComboBoxItem Content="直连 GitHub"/>
                <ComboBoxItem Content="自动（镜像失败回退直连）"/>
              </ComboBox>
            </StackPanel>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,12">
              <CheckBox x:Name="chkSparse" Content="只取指定目录" VerticalAlignment="Center"
                        ToolTip="sparse-checkout：只检出这几个目录，大仓库能省一大半时间"/>
              <TextBox x:Name="txtSparsePath" Width="320" Margin="8,0,8,0"
                       ToolTip="多个目录用空格分隔，例如 apps/web docs"/>
            </StackPanel>

            <StackPanel Grid.Row="7" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnClone" Content="开始克隆" Style="{StaticResource PrimaryBtn}" Margin="0,0,8,0"/>
              <Button x:Name="btnOpenDir" Content="打开目录" Margin="0,0,8,0" IsEnabled="False"/>
              <Button x:Name="btnGitAccel" Content="写入 git 全局加速" Margin="18,0,8,0"
                      ToolTip="在 ~/.gitconfig 里加 url.insteadOf，让所有 git clone/fetch 都自动走镜像"/>
              <Button x:Name="btnGitAccelOff" Content="撤销加速" Margin="0,0,8,0"/>
            </StackPanel>

            <StackPanel Grid.Row="8" Grid.Column="0" Grid.ColumnSpan="3" VerticalAlignment="Bottom">
              <ProgressBar x:Name="pbClone" Style="{StaticResource Bar}" Minimum="0" Maximum="100" Value="0" Margin="0,0,0,8"/>
              <TextBlock x:Name="lblCloneStatus" Text="待开始" Foreground="#5A6373" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>
        </TabItem>

        <TabItem Header="下载 Release">
          <Grid Margin="18,8,18,14">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="86"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="150" MinHeight="110"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*" MinHeight="32"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtRepo" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,8" Text="l0ng-ai/openidea"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="版本" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <ComboBox x:Name="txtTag" Grid.Row="1" Grid.Column="1" Margin="0,0,8,8" IsEditable="True"
                      Text="latest" ToolTip="可直接填 latest 或具体版本号，也可点右侧「版本列表」挑选"/>
            <Button x:Name="btnVersions" Grid.Row="1" Grid.Column="2" Content="版本列表" Margin="0,0,0,8"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="文件名匹配" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtAsset" Grid.Row="2" Grid.Column="1" Margin="0,0,0,8" Text="*x64-setup.exe"/>
            <Button x:Name="btnList" Grid.Row="2" Grid.Column="2" Content="查看文件" Margin="8,0,0,8"/>

            <ListBox x:Name="lstAssets" Grid.Row="3" Grid.Column="0" Grid.ColumnSpan="3"
                     Margin="0,0,0,10" FontFamily="Consolas" SelectionMode="Extended"
                     VerticalAlignment="Stretch" VerticalContentAlignment="Top"
                     ScrollViewer.VerticalScrollBarVisibility="Auto"
                     ToolTip="按住 Ctrl / Shift 可多选，然后点「下载选中」批量下载"/>

            <TextBlock Grid.Row="4" Grid.Column="0" Text="保存目录" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtOutDir" Grid.Row="4" Grid.Column="1" Margin="0,0,0,8"/>
            <StackPanel Grid.Row="4" Grid.Column="2" Orientation="Horizontal" Margin="8,0,0,8">
              <Button x:Name="btnPickOut" Content="浏览" Margin="0,0,8,0"/>
              <Button x:Name="btnOpenOut" Content="打开目录" ToolTip="在资源管理器里打开保存目录"/>
            </StackPanel>

            <StackPanel Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,12">
              <TextBlock Text="测速时长" VerticalAlignment="Center" Foreground="#3C4658"/>
              <TextBox x:Name="txtProbe" Width="54" Margin="8,0,6,0" Text="5"/>
              <TextBlock Text="秒" VerticalAlignment="Center" Foreground="#3C4658"/>
              <TextBlock Text="直连与各镜像并行测速，挑最快的那个" Foreground="#8A93A3" Margin="16,0,0,0"
                         VerticalAlignment="Center" FontSize="12"/>
              <CheckBox x:Name="chkOnlyOs" Content="只看 Windows 文件" IsChecked="True" Margin="22,0,0,0"
                        VerticalAlignment="Center"
                        ToolTip="隐藏 dmg / rpm / deb / AppImage 等其它系统的文件；通用的 zip、json、sig 照常显示"/>
            </StackPanel>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnProbe" Content="测速" Margin="0,0,8,0"/>
              <Button x:Name="btnDownload" Content="下载选中" Style="{StaticResource PrimaryBtn}" Margin="0,0,8,0"/>
              <Button x:Name="btnDownloadAll" Content="下载全部匹配" Margin="0,0,8,0"
                      ToolTip="把「文件名匹配」命中的文件全部排队下载"/>
              <Button x:Name="btnCancel" Content="取消" Margin="0,0,8,0" IsEnabled="False"/>
            </StackPanel>

            <StackPanel Grid.Row="7" Grid.Column="0" Grid.ColumnSpan="3" VerticalAlignment="Bottom">
              <ProgressBar x:Name="pb" Style="{StaticResource Bar}" Minimum="0" Maximum="100" Value="0" Margin="0,0,0,8"/>
              <TextBlock x:Name="lblStatus" Text="待开始" Foreground="#5A6373" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>
        </TabItem>

        <TabItem Header="下载仓库文件">
          <Grid Margin="18,8,18,14">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="86"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*" MinHeight="32"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtFileRepo" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,8"
                     Text="l0ng-ai/openidea"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="引用" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtFileRef" Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,8"
                     Text="HEAD" ToolTip="分支 / tag / commit，留 HEAD 表示跟仓库默认分支"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="文件路径" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtFilePath" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,8"
                     Text="package.json" ToolTip="仓库内的相对路径，如 src/main.rs"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="保存到" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="#3C4658"/>
            <TextBox x:Name="txtFileOut" Grid.Row="3" Grid.Column="1" Margin="0,0,0,8"/>
            <Button x:Name="btnPickFileOut" Grid.Row="3" Grid.Column="2" Content="浏览" Margin="8,0,0,8"/>

            <StackPanel Grid.Row="4" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnFileDownload" Content="下载这个文件" Style="{StaticResource PrimaryBtn}" Margin="0,0,8,0"/>
              <Button x:Name="btnFileOpenDir" Content="打开目录" Margin="0,0,8,0" IsEnabled="False"/>
            </StackPanel>

            <TextBlock Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Foreground="#8A93A3" Margin="0,0,0,8"
                       FontSize="12" TextWrapping="Wrap"
                       Text="走 raw.githubusercontent.com 的镜像通道，不依赖 GitHub API，适合随手取仓库里的单个源码 / 配置文件。"/>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3" VerticalAlignment="Bottom">
              <ProgressBar x:Name="pbFile" Style="{StaticResource Bar}" Minimum="0" Maximum="100" Value="0" Margin="0,0,0,8"/>
              <TextBlock x:Name="lblFileStatus" Text="待开始" Foreground="#5A6373" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>
        </TabItem>

        <TabItem Header="镜像源">
          <Grid Margin="18,8,18,12">
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="148"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="96"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Margin="0,0,0,10" Foreground="#8A93A3" FontSize="12" TextWrapping="Wrap"
                       Text="测速与下载都只用勾上的镜像。内置镜像来自 mirrors.txt（不能删，只能启用/停用）；自己加的镜像存进 mirrors-user.txt，可随时删除。"/>

            <TextBlock Grid.Row="1" Text="内置镜像（不可删除，只能勾选是否启用）" FontWeight="SemiBold" Foreground="#3C4658" Margin="0,0,0,6"/>
            <Border Grid.Row="2" Background="#F7F9FD" CornerRadius="10" BorderBrush="#E5EAF3" BorderThickness="1" Padding="10,6">
              <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel x:Name="pnlMirrorBuiltin"/>
              </ScrollViewer>
            </Border>

            <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="0,12,0,4">
              <TextBox x:Name="txtNewMirror" Width="430" Margin="0,0,8,0"
                       ToolTip="例如 https://ghproxy.net/ 或 https://ghfast.top/"/>
              <Button x:Name="btnAddMirror" Content="添加自定义镜像" Style="{StaticResource PrimaryBtn}"/>
            </StackPanel>

            <TextBlock Grid.Row="4" Text="自定义镜像（可勾选、可删除）" FontWeight="SemiBold" Foreground="#3C4658" Margin="0,8,0,6"/>
            <Border Grid.Row="5" Background="#F7F9FD" CornerRadius="10" BorderBrush="#E5EAF3" BorderThickness="1" Padding="10,6">
              <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel x:Name="pnlMirrorCustom"/>
              </ScrollViewer>
            </Border>

            <TextBlock x:Name="lblMirrorState" Grid.Row="6" Foreground="#5A6373" TextWrapping="Wrap" Margin="2,10,0,0"/>
          </Grid>
        </TabItem>
      </TabControl>
    </Border>

    <Border Grid.Row="2" Style="{StaticResource Card}">
      <Grid Margin="16,12,16,14">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,8">
          <TextBlock Text="运行日志" FontWeight="SemiBold" Foreground="#3C4658" VerticalAlignment="Center"/>
          <Button x:Name="btnClear" Content="清空" Padding="11,3" FontSize="12" Margin="12,0,0,0"/>
        </StackPanel>
        <TextBox x:Name="txtLog" Grid.Row="1" IsReadOnly="True" FontFamily="Consolas" FontSize="12"
                 Background="#FAFBFE" BorderBrush="#E5EAF3" VerticalScrollBarVisibility="Auto"
                 TextWrapping="Wrap" Padding="10,8"/>
      </Grid>
    </Border>

    <Border x:Name="overlay" Grid.RowSpan="3" Background="#E8FFFFFF" CornerRadius="14"
            Visibility="Visible" IsHitTestVisible="False">
      <StackPanel HorizontalAlignment="Center" VerticalAlignment="Center">
        <TextBlock x:Name="lblLoadTitle" Text="正在启动…" FontSize="17" FontWeight="SemiBold"
                   Foreground="#1D2430" HorizontalAlignment="Center"/>
        <TextBlock x:Name="lblLoadSub" Text="加载界面与镜像配置" Foreground="#6B7484" FontSize="12"
                   Margin="0,6,0,16" HorizontalAlignment="Center"/>
        <Border Width="260" Height="6" Background="#E2EAF7" CornerRadius="3">
          <Border x:Name="loadBar" Width="64" Height="6" Background="#2C6BEC" CornerRadius="3" HorizontalAlignment="Left">
            <Border.RenderTransform>
              <TranslateTransform X="-64"/>
            </Border.RenderTransform>
          </Border>
        </Border>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

# ============ 加载 XAML ============
$reader = [System.Xml.XmlNodeReader]::new($xaml)
$window = [System.Windows.Markup.XamlReader]::Load($reader)

# 绑定控件
foreach ($n in 'txtRepo','txtTag','txtAsset','lstAssets','txtOutDir','txtProbe','btnList','btnPickOut',
              'btnProbe','btnDownload','btnDownloadAll','btnCancel','pb','lblStatus','tabs','btnVersions','btnOpenOut','chkOnlyOs',
              'txtFileRepo','txtFileRef','txtFilePath','txtFileOut','btnPickFileOut','btnFileDownload','btnFileOpenDir','pbFile','lblFileStatus',
              'txtCloneUrl','txtBranch','btnBranches','txtCloneDir','txtDepth','chkShallow','chkRecurse','cmbAccel','chkSparse','txtSparsePath','btnGitAccel','btnGitAccelOff',
              'btnPickClone','btnClone','btnOpenDir','pbClone','lblCloneStatus',
              'txtLog','btnClear','pnlMirrorBuiltin','pnlMirrorCustom','txtNewMirror','btnAddMirror','lblMirrorState',
              'overlay','lblLoadTitle','lblLoadSub','loadBar') {
    Set-Variable -Name $n -Value $window.FindName($n) -Scope Script
}

# ============ 通用 UI 辅助 ============
try { $script:CurlExe = Get-CurlExe } catch { $script:CurlExe = 'curl.exe' }
function Log {
    param([string]$Msg)
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Msg
    if ($script:txtLog) {
        $script:txtLog.AppendText($line + "`r`n")
        $script:txtLog.ScrollToEnd()
    }
    try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 } catch { }
}

function Set-Busy {
    param([bool]$Busy)
    foreach ($b in 'btnList','btnProbe','btnDownload','btnDownloadAll','btnVersions','btnBranches','btnFileDownload','btnClone','btnGitAccel','btnGitAccelOff') {
        (Get-Variable -Name $b -Scope Script).Value.IsEnabled = -not $Busy
    }
    $script:btnCancel.IsEnabled = $Busy
}

# ============ 加载遮罩 ============
$script:LoadCount = 1          # 初始 1：启动时的“正在启动”由 BootTimer 收尾
$script:LoadX = -64
$script:LoadTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:LoadTimer.Interval = [TimeSpan]::FromMilliseconds(18)
$script:LoadTimer.Add_Tick({
    $script:LoadX += 9
    if ($script:LoadX -gt 196) { $script:LoadX = -64 }
    try { $script:loadBar.RenderTransform.X = $script:LoadX } catch { }
})

function Show-Loading {
    param([string]$Title = '正在处理…', [string]$Sub = '')
    if (-not $script:overlay) { return }
    $script:LoadCount++
    try { $script:lblLoadTitle.Text = $Title; $script:lblLoadSub.Text = $Sub } catch { }
    $script:overlay.Visibility = 'Visible'
    if (-not $script:LoadTimer.IsEnabled) { $script:LoadTimer.Start() }
    # 强制重绘，否则阻塞调用开始前遮罩来不及画出来
    try { $script:window.Dispatcher.Invoke([System.Windows.Threading.DispatcherPriority]::Render, [action]{ }) } catch { }
}

function Hide-Loading {
    if (-not $script:overlay) { return }
    $script:LoadCount--
    if ($script:LoadCount -lt 1) {
        $script:LoadCount = 0
        try { $script:LoadTimer.Stop() } catch { }
        $script:overlay.Visibility = 'Collapsed'
    }
}

$script:LoadTimer.Start()

# 自检模式：任务跑完后延迟 2 秒自动关窗，方便命令行/批处理调用时无人值守
function Schedule-Quit {
    if (-not $AutoQuit) { return }
    try {
        $script:QuitTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:QuitTimer.Interval = [TimeSpan]::FromSeconds(2)
        $script:QuitTimer.Add_Tick({
            $script:QuitTimer.Stop()
            try { $script:window.Close() } catch { }
        })
        $script:QuitTimer.Start()
    } catch { }
}

$script:Ranked = @()      # 测速结果（按速度降序）
$script:Assets = @()      # 当前版本的文件列表
$script:ShownAssets = @() # 过滤后真正显示的那部分
$script:SuppressAssetSel = $false
$script:ProbeItems = @()
$script:DownloadJob = $null
$script:DlQueue = @()
$script:DlBatchTotal = 1
$script:DlBatchDone = 0
$script:PendingFile = $null
$script:CloneJob = $null
$script:AutoTest = $AutoTest

# ============ 测速（并行） ============
$script:ProbeTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ProbeTimer.Interval = [TimeSpan]::FromMilliseconds(300)

function Start-Probe {
    param($Sources, [int]$Seconds)

    Cleanup-Probe
    $script:ProbeItems = @()
    foreach ($s in $Sources) {
        $tmp = [IO.Path]::GetTempFileName()
        $p = Start-Process -FilePath $script:CurlExe `
            -ArgumentList "-s -L --ssl-no-revoke --max-time $Seconds -o `"$tmp`" `"$($s.Url)`"" `
            -PassThru -WindowStyle Hidden
        $script:ProbeItems += [pscustomobject]@{
            Name = $s.Name; Url = $s.Url; Proc = $p; Tmp = $tmp; Done = $false; Size = 0
            Start = Get-Date; End = $null
        }
    }
    $script:ProbeTimer.Start()
    Set-Busy $true
}

function Update-Probe {
    $done = 0
    foreach ($it in $script:ProbeItems) {
        if ($it.Done) { $done++; continue }
        try { $it.Size = (Get-Item -LiteralPath $it.Tmp -ErrorAction Stop).Length } catch { }
        if ($it.Proc.HasExited) {
            $it.End = Get-Date; $it.Done = $true; $done++
        }
    }
    $script:lblStatus.Text = "测速中… 完成 $done / $($script:ProbeItems.Count)"
    if ($done -eq $script:ProbeItems.Count -and $script:ProbeItems.Count -gt 0) {
        Stop-Probe
    }
}

function Stop-Probe {
    $script:ProbeTimer.Stop()
    $ranked = @()
    foreach ($it in $script:ProbeItems) {
        $sec = [math]::Max((($(if ($it.End) { $it.End } else { Get-Date })) - $it.Start).TotalSeconds, 0.01)
        $mbps = [math]::Round(($it.Size / 1MB) / $sec, 2)
        $ranked += [pscustomobject]@{ Name = $it.Name; Url = $it.Url; MBps = $mbps; Bytes = $it.Size }
    }
    $good = @($ranked | Where-Object { $_.Bytes -gt 0 } | Sort-Object MBps -Descending)
    $bad = @($ranked | Where-Object { $_.Bytes -eq 0 })

    Log "测速结果："
    foreach ($r in $good) { Log ("  {0,-22} {1,7:N2} MB/s" -f $r.Name, $r.MBps) }
    foreach ($r in $bad) { Log ("  {0,-22} 不可用" -f $r.Name) }

    $script:Ranked = $good
    if ($good.Count -eq 0) {
        $script:lblStatus.Text = "全部源都不可用"
        Log "所有源均不可用，请检查网络或 mirrors.txt"
    } else {
        $script:lblStatus.Text = "最快：$($good[0].Name)  $($good[0].MBps) MB/s"
    }
    Set-Busy $false

    if ($script:PendingFile -and $good.Count -gt 0) {
        Start-FileTransfer -Best $good[0]
        return
    }
    if ($script:AutoTest -and $good.Count -gt 0) {
        $script:AutoTest = $false
        if ($script:AutoBatch) {
            $pat = $script:txtAsset.Text.Trim()
            $hits = @($script:Assets | Where-Object { $_.name -like $pat })
            Log "【自检】批量下载 $($hits.Count) 个文件"
            Start-DownloadBatch -Assets $hits
        } else {
            Start-Download
        }
    }
}

function Cleanup-Probe {
    foreach ($it in $script:ProbeItems) {
        try { if (-not $it.Proc.HasExited) { $it.Proc.Kill() } } catch { }
        Remove-Item -LiteralPath $it.Tmp -Force -ErrorAction SilentlyContinue
    }
    $script:ProbeItems = @()
}

$script:ProbeTimer.Add_Tick({
    try { Update-Probe } catch { Log ("✗ 测速回调异常: " + $_.Exception.Message) }
})

# ============ 下载 ============
function Get-CurrentAsset {
    if ($script:Assets.Count -eq 0) {
        throw "请先点「查看文件」拉取版本信息"
    }
    $idx = $script:lstAssets.SelectedIndex
    if ($idx -lt 0) { throw "请在列表里选择要下载的文件" }
    return $script:ShownAssets[$idx]
}

$script:DlTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DlTimer.Interval = [TimeSpan]::FromMilliseconds(400)

# 下载 release 资源前自动测源：并行各取前 1MB，按真实速度排序（不用手动点「测速」）
function Measure-AssetSources {
    param([string]$Url, [int]$TimeoutSec = 5)

    if ($Url -notmatch '^https://(github\.com|objects\.githubusercontent\.com|[a-z0-9\.\-]*github[a-z0-9\.\-]*)/') { return @() }

    $curl = if ($script:CurlExe) { $script:CurlExe } else { 'curl.exe' }
    $cands = @()
    foreach ($m in @(Get-MirrorList)) {
        $cands += [pscustomobject]@{ Name = ($m.TrimEnd('/') -replace '^https?://', ''); Url = "$m$Url" }
    }
    $cands += [pscustomobject]@{ Name = 'GitHub 直连'; Url = $Url }

    $tmp = Join-Path $env:TEMP ("ghdl-asrc-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $jobs = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($c in $cands) {
        $i++
        $out = Join-Path $tmp "o$i.txt"
        try {
            # 必须用单字符串 ArgumentList，数组形式下 -o 会失效
            $p = Start-Process -FilePath $curl -PassThru -WindowStyle Hidden -RedirectStandardOutput $out `
                -ArgumentList ('-s -L -o NUL -r 0-1048575 --max-time ' + $TimeoutSec + ' --ssl-no-revoke -w "%{size_download} %{time_total} %{speed_download}" ' + $c.Url)
            [void]$jobs.Add([pscustomobject]@{ Name = $c.Name; Url = $c.Url; Proc = $p; Out = $out })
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
            $res += [pscustomobject]@{
                Name = $jb.Name; Url = $jb.Url; Bytes = [long]$bytes
                Seconds = [math]::Round($sec, 2); MBps = [math]::Round($spd / 1MB, 2)
            }
        }
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue

    # 低于 30 KB/s 视为不可用；都不行时返回全部（交给正式下载的 --retry 兜底）
    $fast = @($res | Where-Object { $_.MBps -ge 0.03 } | Sort-Object MBps -Descending)
    if ($fast.Count -gt 0) { return $fast }
    return @($res | Sort-Object MBps -Descending)
}

function Start-Download {
    param([object]$Asset)

    if ($Asset) { $asset = $Asset }
    else {
        try { $asset = Get-CurrentAsset } catch { Log "✗ $($_.Exception.Message)"; return }
    }

    $outDir = $script:txtOutDir.Text.Trim()
    if (-not $outDir) { $outDir = "$env:USERPROFILE\Downloads"; $script:txtOutDir.Text = $outDir }
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

    $dst = Join-Path $outDir $asset.name
    $url = $asset.browser_download_url

    if ($script:Ranked.Count -eq 0) {
        Show-Loading -Title '正在挑选最快下载源…' -Sub '并行取样前 1 MB 比吞吐，几秒就好'
        Log "下载前自动测速选源（不用手动点「测速」）…"
        $auto = @(Measure-AssetSources -Url $url)
        if ($auto.Count -gt 0) {
            foreach ($r in $auto) { Log ("  {0,-22} {1,7:N2} MB/s" -f $r.Name, $r.MBps) }
            $script:Ranked = $auto
            $best = $auto[0]; $srcUrl = $best.Url; $srcName = $best.Name
            Log "  选中最快：$srcName（$($best.MBps) MB/s）"
        } else {
            Log "  ✗ 所有源都没取到数据，退回直连"
            $srcUrl = $url; $srcName = 'GitHub 直连'
        }
        Hide-Loading
    } else {
        $best = $script:Ranked[0]; $srcUrl = $best.Url; $srcName = $best.Name
    }

    # 已下过 / 下了一半：能续就续，完整的直接跳过
    $resume = ''
    if (Test-Path -LiteralPath $dst) {
        $have = (Get-Item -LiteralPath $dst).Length
        if ($asset.size -gt 0 -and $have -eq $asset.size) {
            Log "✓ 已存在且大小一致，跳过：$($asset.name)"
            Start-NextDownload
            return
        }
        if ($asset.size -gt 0 -and $have -gt 0 -and $have -lt $asset.size) {
            $resume = ' -C -'
            Log "  已有 $([math]::Round($have/1MB,2)) MB，断点续传"
        }
    }

    Log "下载 $($asset.name)（$([math]::Round($asset.size/1MB,2)) MB）← $srcName"
    $p = Start-Process -FilePath $script:CurlExe `
        -ArgumentList "-L -sS --ssl-no-revoke --retry 3 --retry-delay 2 --connect-timeout 20$resume -o `"$dst`" `"$srcUrl`"" `
        -PassThru -WindowStyle Hidden

    $script:DownloadJob = [pscustomobject]@{
        Proc = $p; Dst = $dst; Expected = $asset.size; Name = $asset.name; Mode = 'asset'
        Start = Get-Date; LastSize = 0; LastTick = Get-Date
    }
    $script:pb.IsIndeterminate = $false
    $script:pb.Value = 0
    $script:DlTimer.Start()
    Set-Busy $true
    $script:btnCancel.IsEnabled = $true
}

# ---- 队列：多个文件顺序下载 ----
function Start-DownloadBatch {
    param($Assets)

    $list = @($Assets)
    if ($list.Count -eq 0) { Log "✗ 没有可下载的文件"; return }
    $script:DlQueue = $list
    $script:DlBatchTotal = $list.Count
    $script:DlBatchDone = 0
    if ($list.Count -gt 1) { Log "已排队 $($list.Count) 个文件，逐个下载" }
    Start-NextDownload
}

function Start-NextDownload {
    if (@($script:DlQueue).Count -eq 0) {
        if ($script:DlBatchTotal -gt 1) { Log "队列完成：成功 $($script:DlBatchDone)/$($script:DlBatchTotal)" }
        Schedule-Quit
        return
    }
    $a = @($script:DlQueue)[0]
    $script:DlQueue = @(@($script:DlQueue) | Select-Object -Skip 1)
    if ($script:DlBatchTotal -gt 1) {
        Log "——— 队列 $($script:DlBatchDone + 1)/$($script:DlBatchTotal)：$($a.name) ———"
    }
    Start-Download -Asset $a
}

function Update-Download {
    $j = $script:DownloadJob
    if (-not $j) { $script:DlTimer.Stop(); return }

    $size = 0
    try { $size = (Get-Item -LiteralPath $j.Dst -ErrorAction Stop).Length } catch { }

    $now = Get-Date
    $prevMb = [double]$j.LastSize
    $dt = [math]::Max(($now - $j.LastTick).TotalSeconds, 0.01)
    $speed = (($size - $j.LastSize) / 1MB) / $dt
    $j.LastSize = $size; $j.LastTick = $now

    if ($j.Expected -gt 0) {
        $script:pb.Value = [math]::Min(100, ($size / $j.Expected) * 100)
    } else {
        $script:pb.IsIndeterminate = $true
    }
    $script:lblStatus.Text = ("{0:N1} MB / {1:N1} MB   {2:N2} MB/s" -f ($size/1MB), ($j.Expected/1MB), $speed)

    if ($j.Proc.HasExited) { Finish-Download }
}

function Finish-Download {
    $script:DlTimer.Stop()
    $j = $script:DownloadJob
    $script:DownloadJob = $null
    Set-Busy $false
    $script:btnCancel.IsEnabled = $false
    $script:pb.IsIndeterminate = $false

    $isFile = ($j.Mode -eq 'file')
    $bar = if ($isFile) { $script:pbFile } else { $script:pb }
    $lbl = if ($isFile) { $script:lblFileStatus } else { $script:lblStatus }
    $bar.IsIndeterminate = $false

    if (-not (Test-Path -LiteralPath $j.Dst)) { Log "✗ 下载失败：文件未生成"; $lbl.Text = '失败'; if (-not $isFile) { Schedule-Quit }; return }

    $f = Get-Item -LiteralPath $j.Dst
    $sizeWarn = $false
    if ($j.Expected -gt 0 -and $f.Length -ne $j.Expected) {
        # GitHub 的 size 字段不一定准（同一仓库的 .sig 报 428、实际 440），保留文件只做提示
        $sizeWarn = $true
        Log "⚠ 大小与元数据不一致（$($f.Length) / $($j.Expected)），文件保留，可正常使用"
    }

    $hash = Get-Sha256 -Path $j.Dst
    $bar.Value = 100
    if ($sizeWarn) { $lbl.Text = "完成（大小与元数据不一致）：$($f.Name)" }
    else { $lbl.Text = "完成：$($f.Name)" }
    Log "✓ 下载完成 $($f.FullName)"
    Log "  大小 $($f.Length) 字节 ($([math]::Round($f.Length/1MB,2)) MB)"
    Log "  SHA256 $hash"

    if ($isFile) {
        $script:btnFileOpenDir.IsEnabled = $true
        $script:btnFileOpenDir.Tag = $f.DirectoryName
        Schedule-Quit
        return
    }

    $script:DlBatchDone++
    Start-NextDownload
}

$script:DlTimer.Add_Tick({
    try { Update-Download } catch {
        Log ("✗ 下载回调异常: " + $_.Exception.Message)
        $script:DlTimer.Stop()
        Set-Busy $false
    }
})

# ============ 克隆 ============
function Get-GitExe {
    $c = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $p = Join-Path $env:ProgramFiles 'Git\cmd\git.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    throw "未找到 git，请先安装 Git for Windows"
}

$script:CloneTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:CloneTimer.Interval = [TimeSpan]::FromMilliseconds(900)
$script:CloneTickErrs = 0

# 只读文件尾部若干字节，避免把大日志整体读进内存
function Read-FileTail {
    param([string]$Path, [int]$Bytes = 3072)
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return '' }
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $len = $fs.Length
            if ($len -le 0) { return '' }
            $start = [math]::Max(0, $len - $Bytes)
            $fs.Position = $start
            $buf = New-Object byte[] ([int]($len - $start))
            $null = $fs.Read($buf, 0, $buf.Length)
            return [Text.Encoding]::UTF8.GetString($buf)
        } finally { $fs.Dispose() }
    } catch { return '' }
}

# 用仓库压缩包（archive/HEAD.zip）做 5 秒吞吐测试，比 ls-remote 更能反映真实下载速度
function Measure-GitSources {
    param([string]$PlainUrl, [int]$TimeoutSec = 5)

    $base = $PlainUrl -replace '\.git$', ''
    $zipUrl = "$base/archive/HEAD.zip"
    $curl = if ($script:CurlExe) { $script:CurlExe } else { 'curl.exe' }

    $cands = @()
    if ($base -match '^https://github\.com/') {
        foreach ($m in @(Get-MirrorList)) {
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

function Start-CloneAttempt {
    param([string]$Url, [string]$Label, [string]$Dest, [string]$ArgBase, $Candidates, [int]$Index, [string]$Raw, [string]$Sparse = '')

    $git = Get-GitExe
    $errFile = Join-Path $env:TEMP ("ghdl-clone-err-{0}.log" -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    $outFile = [IO.Path]::ChangeExtension($errFile, '.out')
    $fullArgs = "$ArgBase `"$Url`" `"$Dest`""
    Log "  源: $Url"
    $p = Start-Process -FilePath $git -ArgumentList $fullArgs -PassThru -WindowStyle Hidden `
        -RedirectStandardError $errFile -RedirectStandardOutput $outFile

    $script:CloneJob = [pscustomobject]@{
        Proc       = $p
        Dest       = $Dest
        ErrFile    = $errFile
        Url        = $Url
        Label      = $Label
        ArgBase    = $ArgBase
        Raw        = $Raw
        Candidates = $Candidates
        Index      = $Index
        Sparse     = $Sparse
        Start      = Get-Date
        LastSize   = 0
        LastTick   = Get-Date
        StallTick  = Get-Date
    }
    $script:pbClone.IsIndeterminate = $true
    $script:CloneTimer.Start()
    Set-Busy $true
}

function Start-Clone {
    param([string]$Mode = 'mirror', [switch]$IsRetry)

    $raw = $script:txtCloneUrl.Text.Trim()
    if (-not $raw) { Log "✗ 请填写仓库地址"; return }

    $target = $script:txtCloneDir.Text.Trim()
    if (-not $target) {
        $target = Join-Path $env:USERPROFILE 'source\repos'
        $script:txtCloneDir.Text = $target
    }
    if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }

    # 目录名取仓库名
    $repoName = ($raw.TrimEnd('/') -split '/')[-1] -replace '\.git$', ''
    $dest = Join-Path $target $repoName

    if ((Test-Path -LiteralPath $dest) -and -not $IsRetry) {
        $empty = -not (Get-ChildItem -LiteralPath $dest -Force -ErrorAction SilentlyContinue)
        if (-not $empty) { Log "✗ 目标已存在且非空：$dest"; return }
    }
    if ($IsRetry -and (Test-Path -LiteralPath $dest)) {
        Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
    }

    # 统一成 https 形式，方便拆出候选源
    $plain = $raw
    if ($plain -match '^[\w\.\-]+/[\w\.\-]+$') { $plain = "https://github.com/$plain" }
    $plain = $plain.TrimEnd('/')
    if ($plain -match '^https://github\.com/' -and -not $plain.EndsWith('.git')) { $plain += '.git' }

    # 选源
    if ($Mode -eq 'direct') {
        $candidates = @([pscustomobject]@{ Label = '直连 github.com'; Url = $plain })
    } elseif ($plain -match '^https://github\.com/') {
        Show-Loading -Title '正在测速挑选克隆源…' -Sub '各镜像与直连并行取包，每个源最多 5 秒'
        Log '克隆源测速中（各镜像与直连并行下载仓库压缩包，各 5 秒）…'
        $probe = @(Measure-GitSources -PlainUrl $plain)
        if ($probe.Count -eq 0) {
            Log '  ✗ 所有源都没响应，退而先试直连'
            $probe = @([pscustomobject]@{ Label = '直连 github.com'; Url = $plain; KbPerSec = 0; GotKB = 0 })
        }
        foreach ($b in $probe) { Log ("  {0,-34} {1,7} KB/s（5 秒内测 {3} KB）" -f $b.Label, $b.KbPerSec, 5, $b.GotKB) }
        Hide-Loading
        $candidates = @($probe | ForEach-Object { [pscustomobject]@{ Label = $_.Label; Url = $_.Url } })
        Log ("  选中最快：{0}（{1} KB/s）" -f $candidates[0].Label, $probe[0].KbPerSec)
    } else {
        Log "  该地址不是 github.com，只能直连"
        $candidates = @([pscustomobject]@{ Label = '直连'; Url = $plain })
    }

    $depth = $script:txtDepth.Text.Trim()
    if (-not $depth) { $depth = '1' }

    $argBase = "clone --progress"
    if ($script:chkShallow.IsChecked) { $argBase += " --depth $depth" }
    $branch = $script:txtBranch.Text.Trim()
    if ($branch) { $argBase += " -b `"$branch`"" }
    if ($script:chkRecurse.IsChecked) { $argBase += " --recurse-submodules" }

    # 只取指定目录：要配套 --filter=blob:none --sparse，克隆完再 sparse-checkout set
    $sparsePaths = ''
    if ($script:chkSparse.IsChecked) {
        $sparsePaths = $script:txtSparsePath.Text.Trim()
        if (-not $sparsePaths) { Log "✗ 勾了「只取指定目录」但没填目录，例如 apps/web"; return }
        $argBase += " --filter=blob:none --sparse"
        Log "  稀疏克隆目录：$sparsePaths"
    }

    $script:CloneSparse = $sparsePaths
    Log "克隆 → $dest"
    Start-CloneAttempt -Url $candidates[0].Url -Label $candidates[0].Label -Dest $dest `
        -ArgBase $argBase -Candidates $candidates -Index 0 -Raw $raw -Sparse $sparsePaths
}

function Update-Clone {
    $j = $script:CloneJob
    if (-not $j) { $script:CloneTimer.Stop(); return }

    # 进度取自 git 自己的 --progress 输出（只读 err 文件尾部，成本极低）
    $tail = Read-FileTail $j.ErrFile
    $mb = 0.0
    $pct = -1
    $phase = '正在接收对象'

    if ($tail) {
        $pctMatches = [regex]::Matches($tail, '(\d+)% \((\d+)/(\d+)\)')
        if ($pctMatches.Count -gt 0) { $pct = [int]$pctMatches[$pctMatches.Count - 1].Groups[1].Value }

        $lastMb = [regex]::Match($tail, '([\d.]+)\s*MiB')
        foreach ($m in [regex]::Matches($tail, '([\d.]+)\s*MiB')) { $lastMb = $m }
        if ($lastMb.Success) { $mb = [double]$lastMb.Groups[1].Value }

        if ($tail -match 'Updating files:') { $phase = '正在检出工作区'; $pct = 100 }
        elseif ($tail -match 'Resolving deltas:') { $phase = '正在整理增量' }
        elseif ($tail -match 'remote: (Counting|Compressing)') { $phase = '服务端正在打包' }
    } else {
        # 没有进度输出时退回包大小估算
        try {
            $packDir = Join-Path $j.Dest '.git\objects\pack'
            if (Test-Path -LiteralPath $packDir) {
                $mb = (Get-ChildItem -LiteralPath $packDir -File -ErrorAction SilentlyContinue |
                       Measure-Object -Property Length -Sum).Sum / 1MB
            }
        } catch { $mb = 0 }
    }

    $now = Get-Date
    $prevMb = [double]$j.LastSize
    $dt = [math]::Max(($now - $j.LastTick).TotalSeconds, 0.01)
    $speed = ([double]$mb - $j.LastSize) / $dt
    if ($speed -lt 0) { $speed = 0 }
    $j.LastSize = [double]$mb; $j.LastTick = $now
    if ($mb -gt ($prevMb + 0.01)) { $j.StallTick = $now }
    $noData = [math]::Round(($now - $j.StallTick).TotalSeconds, 0)
    $elapsed = [math]::Round(($now - $j.Start).TotalSeconds, 1)

    if ($j.Proc.HasExited) { Finish-Clone } else {
        # 卡死判定：60 秒没有任何数据增长（镜像站打包卡住时就是这样），自动换下一个源
        if ($noData -ge 60) {
            Log ("  ✗ {0} 连续 {1} 秒没有数据，判定卡住，中止并换源" -f $j.Label, $noData)
            try { $j.Proc.Kill() } catch { }
            Start-Sleep -Milliseconds 300
            $script:CloneTimer.Stop()
            $script:CloneJob = $null
            $nextIdx = $j.Index + 1
            if ($nextIdx -lt @($j.Candidates).Count) {
                if (Test-Path -LiteralPath $j.Dest) { Remove-Item -LiteralPath $j.Dest -Recurse -Force -ErrorAction SilentlyContinue }
                $nb = $j.Candidates[$nextIdx]
                Log ("  改用：{0}" -f $nb.Label)
                Start-CloneAttempt -Url $nb.Url -Label $nb.Label -Dest $j.Dest -ArgBase $j.ArgBase `
                    -Candidates $j.Candidates -Index $nextIdx -Raw $j.Raw -Sparse "$($j.Sparse)"
            } else {
                $script:pbClone.IsIndeterminate = $false
                Set-Busy $false
                Log '✗ 所有源都卡住了。可稍后重试，或把「加速方式」改成「直连」'
            }
            return
        }
        if ($pct -ge 0 -and $pct -lt 100 -and $phase -eq '正在接收对象') {
            $script:pbClone.IsIndeterminate = $false
            $script:pbClone.Value = $pct
        } elseif ($pct -lt 0) {
            $script:pbClone.IsIndeterminate = $true
        }
        $script:lblCloneStatus.Text = ("{0}  {1:N1} MB  {2:N2} MB/s  {3}s" -f $phase, $mb, $speed, $elapsed)
    }
}

function Finish-Clone {
    $script:CloneTimer.Stop()
    $j = $script:CloneJob
    $script:CloneJob = $null
    $script:pbClone.IsIndeterminate = $false
    Set-Busy $false

    # 5.1 下 Start-Process 返回对象的 ExitCode 可能取到空值，此时用仓库完整性兜底
    $code = $null
    try { $j.Proc.Refresh(); $code = $j.Proc.ExitCode } catch { }
    if ($null -eq $code -or "$code" -eq '') {
        $gitOk = $false
        try {
            if (Test-Path -LiteralPath (Join-Path $j.Dest '.git')) {
                $git = Get-GitExe
                $null = & $git -C $j.Dest rev-parse --short HEAD 2>&1
                $gitOk = ($LASTEXITCODE -eq 0)
            }
        } catch { }
        $code = if ($gitOk) { 0 } else { 1 }
    }

    $errText = ''
    if (Test-Path -LiteralPath $j.ErrFile) {
        $errText = (Get-Content -LiteralPath $j.ErrFile -Raw -ErrorAction SilentlyContinue)
    }

    if ($code -eq 0) {
        if ($j.Sparse) {
            $git2 = Get-GitExe
            $want = @($j.Sparse -split '[\s,，]+' | Where-Object { $_ })
            Log "  设置稀疏检出：$($want -join '、')"
            $spArgs = @('-C', $j.Dest, 'sparse-checkout', 'set') + $want
            & $git2 @spArgs 2>&1 | ForEach-Object { if ("$_".Trim()) { Log "  $_" } }
            if ($LASTEXITCODE -eq 0) {
                $missing = @()
                foreach ($w in $want) {
                    $wp = Join-Path $j.Dest (($w.TrimEnd('/')) -replace '/', '\')
                    if (-not (Test-Path -LiteralPath $wp)) { $missing += $w }
                }
                if ($missing.Count -eq 0) {
                    $script:CloneSparseBad = $false
                    Log "✓ 稀疏检出完成（只检出 $($want -join '、')）"
                } else {
                    $script:CloneSparseBad = $true
                    Log "✗ 仓库里没有这些目录：$($missing -join '、') —— 工作区只剩根目录文件"
                    $tops = @(& $git2 -C $j.Dest ls-tree --name-only HEAD 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
                    if ($tops.Count -gt 0) { Log ("  仓库顶层目录/文件：" + (($tops | Select-Object -First 40) -join '  ')) }
                    Log "  把目录名改成上面列出的其中一个（空格分隔可填多个），重新克隆"
                    $script:lblCloneStatus.Text = "完成，但稀疏目录不存在：$($j.Dest)"
                }
            } else {
                Log "✗ sparse-checkout 失败（exit $LASTEXITCODE），仓库仍可当完整仓库用"
            }
        }
        $script:pbClone.Value = 100
        $script:lblCloneStatus.Text = "完成：$($j.Dest)"
        if ($script:CloneSparseBad) {
            Log "! 克隆结束，但稀疏目录不存在，工作区只有根目录文件：$($j.Dest)"
            Log "  换个目录名重来，或取消「只取指定目录」重新克隆一次"
            $script:CloneSparseBad = $false
        } else {
            Log "✓ 克隆完成 $($j.Dest)"
        }
        $script:btnOpenDir.IsEnabled = $true
        $script:btnOpenDir.Tag = $j.Dest
        Remove-Item -LiteralPath $j.ErrFile -Force -ErrorAction SilentlyContinue
        Schedule-Quit
        return
    }

    # 只保留真正的错误行，过滤 git 进度噪音，并截断长度
    $noise = '^(remote: )?(Counting|Compressing|Receiving|Resolving|Updating|Total)'
    $tail = ($errText -split "`r?`n" |
             Where-Object { $_.Trim() -and $_ -notmatch $noise } |
             Select-Object -Last 4) -join ' | '
    if ($tail.Length -gt 400) { $tail = $tail.Substring($tail.Length - 400) }

    Log "✗ 克隆失败（exit $code）"
    if ($tail) { Log "  $tail" }
    $script:lblCloneStatus.Text = "失败"

    # 自动模式：镜像失败则回退直连
    $modeItem = $script:cmbAccel.SelectedIndex
    if ($modeItem -eq 2 -and -not $j.IsRetry) {
        Log "回退：改用直连重试一次"
        Start-Clone -Mode 'direct' -IsRetry
        return
    }
    Schedule-Quit
}

$script:CloneTimer.Add_Tick({
    try { Update-Clone } catch {
        $script:CloneTickErrs++
        if ($script:CloneTickErrs -le 3) { Log ("✗ 克隆回调异常: " + $_.Exception.Message) }
        if ($script:CloneTickErrs -ge 20) {
            $script:CloneTimer.Stop(); Set-Busy $false
            Log "✗ 克隆进度回调连续出错，已停止跟踪（克隆进程可能仍在后台运行）"
        }
    }
})

# ============ 仓库单文件下载 ============
function Start-FileDownload {
    $repo = $script:txtFileRepo.Text.Trim()
    if ($repo -notmatch '/') { Log "✗ 仓库格式应为 owner/repo"; return }
    $ref = $script:txtFileRef.Text.Trim(); if (-not $ref) { $ref = 'HEAD' }
    $path = $script:txtFilePath.Text.Trim().TrimStart('/')
    if (-not $path) { Log "✗ 请填写仓库内的文件路径"; return }

    $outDir = $script:txtFileOut.Text.Trim()
    if (-not $outDir) { $outDir = "$env:USERPROFILE\Downloads"; $script:txtFileOut.Text = $outDir }
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

    $plain = "https://raw.githubusercontent.com/$repo/$ref/$path"
    $name = Split-Path -Leaf $path
    $dst = Join-Path $outDir $name

    Log "下载仓库文件：$repo@$ref / $path"
    $script:PendingFile = [pscustomobject]@{ Plain = $plain; Name = $name; Dst = $dst }

    $srcs = [System.Collections.Generic.List[object]]::new()
    $srcs.Add([pscustomobject]@{ Name = 'GitHub 直连'; Url = $plain })
    foreach ($m in Get-MirrorList) {
        $srcs.Add([pscustomobject]@{ Name = ($m.TrimEnd('/') -replace '^https?://', ''); Url = "$m$plain" })
    }
    $script:pbFile.Value = 0
    $script:pbFile.IsIndeterminate = $true
    $script:lblFileStatus.Text = '测速中…'
    Start-Probe -Sources $srcs -Seconds 4
}

function Start-FileTransfer {
    param($Best)

    $pf = $script:PendingFile
    $script:PendingFile = $null
    if (-not $pf) { return }

    Log "  源: $($Best.Name)  $($Best.MBps) MB/s"
    if (Test-Path -LiteralPath $pf.Dst) {
        Log "  目标已存在，覆盖：$($pf.Dst)"
        Remove-Item -LiteralPath $pf.Dst -Force -ErrorAction SilentlyContinue
    }
    $p = Start-Process -FilePath $script:CurlExe `
        -ArgumentList "-L -sS --ssl-no-revoke --retry 3 --retry-delay 2 --connect-timeout 20 -o `"$($pf.Dst)`" `"$($Best.Url)`"" `
        -PassThru -WindowStyle Hidden

    $script:DownloadJob = [pscustomobject]@{
        Proc = $p; Dst = $pf.Dst; Expected = 0; Name = $pf.Name; Mode = 'file'
        Start = Get-Date; LastSize = 0; LastTick = Get-Date
    }
    $script:pbFile.IsIndeterminate = $true
    $script:lblFileStatus.Text = "正在下载 $($pf.Name) …"
    $script:DlTimer.Start()
    Set-Busy $true
    $script:btnCancel.IsEnabled = $true
}

# ============ 版本列表 ============
function Show-BranchPicker {
    param([string[]]$Heads, [string]$Default)

    $order = @{}
    $i = 0
    if ($Default) { $order[$Default] = -100 }
    foreach ($k in 'main', 'master', 'develop', 'dev') { if (-not $order.ContainsKey($k)) { $order[$k] = -50 + $i; $i++ } }
    $sorted = @($Heads | Sort-Object @{ Expression = { if ($order.ContainsKey($_)) { $order[$_] } else { 0 } } }, @{ Expression = { $_ } })
    $script:BrAll = $sorted

    $w = New-Object System.Windows.Window
    $w.Title = '选择分支'
    $w.Width = 460
    $w.Height = 560
    $w.MinWidth = 360
    $w.MinHeight = 380
    $w.WindowStartupLocation = 'CenterOwner'
    $w.Owner = $window
    $w.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#F5F7FB')
    $w.FontFamily = $window.FontFamily
    $w.FontSize = 13

    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(14)

    $rd0 = New-Object System.Windows.Controls.RowDefinition
    $rd0.Height = [System.Windows.GridLength]::Auto
    [void]$grid.RowDefinitions.Add($rd0)
    $rd1 = New-Object System.Windows.Controls.RowDefinition
    $rd1.Height = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    [void]$grid.RowDefinitions.Add($rd1)
    $rd2 = New-Object System.Windows.Controls.RowDefinition
    $rd2.Height = [System.Windows.GridLength]::Auto
    [void]$grid.RowDefinitions.Add($rd2)

    $top = New-Object System.Windows.Controls.StackPanel
    $top.Orientation = 'Vertical'
    $top.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    [System.Windows.Controls.Grid]::SetRow($top, 0)

    $tipText = '未知'
    if ($Default) { $tipText = $Default }
    $tip = New-Object System.Windows.Controls.TextBlock
    $tip.Text = "默认分支：$tipText　｜　上方输入关键字过滤，双击某项或点「使用此分支」"
    $tip.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#8A93A3')
    $tip.FontSize = 12
    $tip.Margin = New-Object System.Windows.Thickness(2, 0, 0, 8)
    [void]$top.Children.Add($tip)

    $search = New-Object System.Windows.Controls.TextBox
    $search.Height = 32
    $search.Padding = New-Object System.Windows.Thickness(8, 0, 8, 0)
    $search.VerticalContentAlignment = 'Center'
    $search.FontSize = 13
    $search.ToolTip = '输入关键字过滤，例如 java、feat、fix'
    [void]$top.Children.Add($search)
    [void]$grid.Children.Add($top)

    $lb = New-Object System.Windows.Controls.ListBox
    $lb.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    $lb.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas')
    $lb.FontSize = 13
    $lb.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#DCE3EE')
    [System.Windows.Controls.VirtualizingStackPanel]::SetIsVirtualizing($lb, $true)
    [System.Windows.Controls.VirtualizingStackPanel]::SetVirtualizationMode($lb, 'Recycling')
    [System.Windows.Controls.Grid]::SetRow($lb, 1)
    [void]$grid.Children.Add($lb)

    $bottom = New-Object System.Windows.Controls.StackPanel
    $bottom.Orientation = 'Horizontal'
    $bottom.HorizontalAlignment = 'Right'
    [System.Windows.Controls.Grid]::SetRow($bottom, 2)

    $count = New-Object System.Windows.Controls.TextBlock
    $count.Text = ''
    $count.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#8A93A3')
    $count.FontSize = 12
    $count.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
    $count.VerticalAlignment = 'Center'
    [void]$bottom.Children.Add($count)

    $btnOk = New-Object System.Windows.Controls.Button
    $btnOk.Content = '使用此分支'
    $btnOk.Width = 96
    $btnOk.Height = 32
    $btnOk.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $btnOk.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#2C6BEC')
    $btnOk.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFFFFF')
    $btnOk.BorderThickness = New-Object System.Windows.Thickness(0)
    [void]$bottom.Children.Add($btnOk)

    $btnCancel = New-Object System.Windows.Controls.Button
    $btnCancel.Content = '取消'
    $btnCancel.Width = 72
    $btnCancel.Height = 32
    [void]$bottom.Children.Add($btnCancel)
    [void]$grid.Children.Add($bottom)

    $w.Content = $grid

    $fill = {
        $q = $search.Text.Trim().ToLower()
        $lb.Items.Clear()
        $n = 0
        foreach ($h in $script:BrAll) {
            if ($q -and $h.ToLower().IndexOf($q) -lt 0) { continue }
            [void]$lb.Items.Add($h)
            $n++
            if ($n -ge 600) { break }
        }
        $count.Text = "命中 $n / 共 $($script:BrAll.Count) 个"
        if ($lb.Items.Count -gt 0) { $lb.SelectedIndex = 0 }
    }

    $search.Add_TextChanged($fill)
    $search.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq 'Down' -and $lb.Items.Count -gt 0) { $lb.SelectedIndex = [Math]::Min($lb.SelectedIndex + 1, $lb.Items.Count - 1); $lb.Focus(); $e.Handled = $true }
        if ($e.Key -eq 'Enter') { $btnOk.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent)); $e.Handled = $true }
    })
    $lb.Add_MouseDoubleClick({ if ($lb.SelectedItem) { $btnOk.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent)) } })
    $btnOk.Add_Click({
        if (-not $lb.SelectedItem) { return }
        $nm = "$($lb.SelectedItem)"
        # 下拉框里只放最近用过的几个分支，避免 1000+ 项卡死
        try {
            if ($script:txtBranch.Items.Contains($nm)) { $script:txtBranch.Items.Remove($nm) }
            $script:txtBranch.Items.Insert(0, $nm)
            while ($script:txtBranch.Items.Count -gt 12) { $script:txtBranch.Items.RemoveAt($script:txtBranch.Items.Count - 1) }
        } catch { }
        $script:txtBranch.Text = $nm
        Log "已选择分支：$nm"
        $w.DialogResult = $true
    })
    $btnCancel.Add_Click({ $w.DialogResult = $false })
    $w.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $w.DialogResult = $false } })

    & $fill
    if ($Default -and $lb.Items.Contains($Default)) {
        $lb.SelectedItem = $Default
        try { $lb.ScrollIntoView($Default) } catch { }
    }
    $search.Focus() | Out-Null
    [void]$w.ShowDialog()
}

function Show-BranchList {
    $raw = $script:txtCloneUrl.Text.Trim()
    if (-not $raw) { Log "✗ 先填仓库地址，再查分支"; return }
    try { $plain = ConvertTo-GitUrl $raw 'direct' } catch { Log "✗ $($_.Exception.Message)"; return }
    if ($plain -match '^https://github\.com/' -and -not $plain.EndsWith('.git')) { $plain = $plain.TrimEnd('/') + '.git' }
    $repo = ConvertTo-RepoSlug $raw

    $cands = @()
    $accel = 0
    try { $accel = [int]$script:cmbAccel.SelectedIndex } catch { }
    if ($accel -ne 1 -and $plain -match '^https://github\.com/') {
        foreach ($m in Get-MirrorList) { $cands += "$m$plain" }
    }
    $cands += $plain

    try { $git = Get-GitExe } catch { Log "✗ $($_.Exception.Message)"; return }

    Set-Busy $true
    Show-Loading -Title '正在查询分支…' -Sub "$repo（走 git ls-remote，不受 API 限流）"
    Log "查询分支：$repo"
    try {
        $lines = $null
        $lastErr = ''
        foreach ($u in $cands) {
            $r = & $git ls-remote --symref $u HEAD 'refs/heads/*' 2>&1
            if ($LASTEXITCODE -eq 0 -and $r) { $lines = @($r | ForEach-Object { "$_".Trim() }); break }
            $lastErr = ($r | Where-Object { "$_" -match 'fatal|error' } | Select-Object -First 1)
        }
        if (-not $lines) { throw "所有源都没返回分支列表 $lastErr" }

        $def = ''
        $heads = @()
        foreach ($ln in $lines) {
            if ($ln -match '^ref:\s+refs/heads/(\S+)\s+HEAD$') { $def = $Matches[1]; continue }
            if ($ln -match '^[0-9a-f]{7,}\s+refs/heads/(\S+)$') { $heads += $Matches[1] }
        }
        $heads = @($heads | Sort-Object -Unique)
        if ($heads.Count -eq 0) { throw '没解析到任何分支（仓库可能是空的）' }

        $defShow = if ($def) { $def } else { '未知（会按远端 HEAD 走）' }
        Log "共 $($heads.Count) 个分支，默认分支：$defShow"
        Hide-Loading
        Set-Busy $false
        $script:BrBusy = $true

        Show-BranchPicker -Heads $heads -Default $def
    } catch {
        Log "✗ 查询分支失败：$($_.Exception.Message)"
    } finally {
        if (-not $script:BrBusy) { Hide-Loading; Set-Busy $false }
        $script:BrBusy = $false
    }
}

function Show-VersionList {
    $repo = ConvertTo-RepoSlug $script:txtRepo.Text.Trim()
    if ($repo -notmatch '/') { Log "✗ 仓库格式应为 owner/repo"; return }
    if ($repo -ne $script:txtRepo.Text.Trim()) { $script:txtRepo.Text = $repo }

    Set-Busy $true
    Show-Loading -Title '正在获取版本列表…' -Sub 'GitHub API，优先走镜像通道'
    Log "查询最近版本：$repo"
    try {
        $headers = @{ 'User-Agent' = 'gh-dl-ui'; 'Accept' = 'application/vnd.github+json' }
        if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "token $($env:GITHUB_TOKEN)" }
        $base = "https://api.github.com/repos/$repo/releases?per_page=20"
        $uris = @(); foreach ($m in Get-MirrorList) { $uris += "$m$base" }; $uris += $base

        $all = $null; $err = ''
        $pp = $script:ProxyParam
    foreach ($u in $uris) {
            try { $all = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20 @pp; break }
            catch {
            $err = $_.Exception.Message
            try {
                $resp = $_.Exception.Response
                if ($resp -and $resp.Headers) {
                    $rv = $resp.Headers['X-RateLimit-Reset']
                    if ($rv) { $script:RateLimitReset = [DateTimeOffset]::FromUnixTimeSeconds([long]$rv).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss') }
                }
            } catch { }
        }
        }
        if (-not $all) { throw $err }
        if (-not ($all -is [array])) { $all = @($all) }

        $cur = $script:txtTag.Text.Trim()
        $script:txtTag.Items.Clear()
        foreach ($r in $all) { [void]$script:txtTag.Items.Add($r.tag_name) }
        if ($cur) { $script:txtTag.Text = $cur } elseif ($all.Count -gt 0) { $script:txtTag.Text = $all[0].tag_name }

        Log "共 $($all.Count) 个版本：$(($all | ForEach-Object { $_.tag_name }) -join '  ')"
        Log "已自动列出 $($script:txtTag.Text) 的文件；在下拉框换版本会自动跟着刷新"
        $script:AutoListAfterVersions = $true
    } catch {
        Log "✗ 获取版本列表失败：$($_.Exception.Message)"
        $m = $_.Exception.Message
        if (Test-RateLimited $m) {
            Log "  提示：$(Get-RateHint)"
            Log "  可改用「克隆仓库」页（走 git 协议，不受 API 限流），或设置环境变量 GITHUB_TOKEN 提额到 5000 次/小时"
        }
    } finally {
        Hide-Loading
        Set-Busy $false
        if ($script:AutoListAfterVersions) {
            $script:AutoListAfterVersions = $false
            Show-AssetList
        }
    }
}


function Set-GitAccel {
    param([switch]$Remove)

    try { $git = Get-GitExe } catch { Log "✗ $($_.Exception.Message)"; return }
    $mirror = @(Get-MirrorList)[0]
    $section = "url.$($mirror)https://github.com/"

    if ($Remove) {
        & $git config --global --remove-section $section 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Log "✓ 已撤销 git 全局加速（移除 $section）" }
        else { Log "· 没有找到加速配置，无需撤销" }
        return
    }

    & $git config --global "$section.insteadOf" 'https://github.com/' 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Log "✓ 已写入 git 全局加速：https://github.com/ → $mirror"
        Log "  之后任何 git clone / fetch / pull 都会自动走镜像，不用再手动加前缀"
    } else {
        Log "✗ 写入失败（exit $LASTEXITCODE）"
    }
}
# ============ 事件绑定 ============
$script:txtOutDir.Text = Join-Path $env:USERPROFILE 'Downloads'
$script:txtCloneDir.Text = Join-Path $env:USERPROFILE 'source\repos'
$script:txtFileOut.Text = Join-Path $env:USERPROFILE 'Downloads'

# 读上次的设置（没有就是默认值）
$st = Read-Settings
if ($st.Count -gt 0) {
    if ($st['repo']) { $script:txtRepo.Text = $st['repo'] }
    if ($st['tag']) { $script:txtTag.Text = $st['tag'] }
    if ($st['asset']) { $script:txtAsset.Text = $st['asset'] }
    if ($st['outdir']) { $script:txtOutDir.Text = $st['outdir'] }
    if ($st['probe'] -match '^\d+$') { $script:txtProbe.Text = $st['probe'] }
    if ($st['onlyThisOs'] -eq '0') { $script:chkOnlyOs.IsChecked = $false }
    if ($st['fileRepo']) { $script:txtFileRepo.Text = $st['fileRepo'] }
    if ($st['fileRef']) { $script:txtFileRef.Text = $st['fileRef'] }
    if ($st['filePath']) { $script:txtFilePath.Text = $st['filePath'] }
    if ($st['fileOut']) { $script:txtFileOut.Text = $st['fileOut'] }
    if ($st['cloneUrl']) { $script:txtCloneUrl.Text = $st['cloneUrl'] }
    if ($st['branch']) { $script:txtBranch.Text = $st['branch'] }
    if ($st['cloneDir']) { $script:txtCloneDir.Text = $st['cloneDir'] }
    if ($st['depth'] -match '^\d+$') { $script:txtDepth.Text = $st['depth'] }
    if ($st['shallow'] -eq '0') { $script:chkShallow.IsChecked = $false }
    if ($st['recurse'] -eq '1') { $script:chkRecurse.IsChecked = $true }
    if ($st['accel'] -match '^\d+$') { $script:cmbAccel.SelectedIndex = [int]$st['accel'] }
    if ($st['sparse'] -eq '1') { $script:chkSparse.IsChecked = $true }
    if ($st['sparsePath']) { $script:txtSparsePath.Text = $st['sparsePath'] }
}

$script:btnPickOut.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择保存目录'
    if ($script:txtOutDir.Text -and (Test-Path -LiteralPath $script:txtOutDir.Text)) { $dlg.SelectedPath = $script:txtOutDir.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:txtOutDir.Text = $dlg.SelectedPath }
})

$script:btnOpenOut.Add_Click({
    $dir = $script:txtOutDir.Text
    if (-not $dir) { $dir = Join-Path $env:USERPROFILE 'Downloads' }
    if (-not (Test-Path -LiteralPath $dir)) {
        try { New-Item -ItemType Directory -Path $dir -Force | Out-Null } catch { }
    }
    if (Test-Path -LiteralPath $dir) {
        Start-Process explorer.exe -ArgumentList "`"$dir`""
    } else {
        Log "✗ 打不开目录：$dir"
    }
})

$script:btnPickClone.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择克隆到哪个目录'
    if ($script:txtCloneDir.Text -and (Test-Path -LiteralPath $script:txtCloneDir.Text)) { $dlg.SelectedPath = $script:txtCloneDir.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:txtCloneDir.Text = $dlg.SelectedPath }
})

$script:btnClear.Add_Click({ $script:txtLog.Clear() })

# ---- 镜像源管理 ----
function Update-MirrorState {
    $on = @(Get-MirrorList).Count
    $total = @(Get-MirrorConfig).Count
    if ($on -eq 0) {
        $script:lblMirrorState.Text = "当前没有启用任何镜像（共 $total 个，全部被停用了）。测速时会退回直连，下载会很慢。"
    } else {
        $script:lblMirrorState.Text = "当前启用 $on / $total 个镜像源；勾选改动立即生效，并写进 mirrors-off.txt"
    }
}

function Build-MirrorRows {
    $script:pnlMirrorBuiltin.Children.Clear()
    $script:pnlMirrorCustom.Children.Clear()
    foreach ($row in @(Get-MirrorConfig)) {
        $panel = if ($row.Kind -eq '内置') { $script:pnlMirrorBuiltin } else { $script:pnlMirrorCustom }

        $line = New-Object System.Windows.Controls.StackPanel
        $line.Orientation = 'Horizontal'
        $line.Margin = '0,2,0,2'

        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = $row.Url
        $cb.IsChecked = [bool]$row.Enabled
        $cb.Tag = $row.Url
        $cb.VerticalAlignment = 'Center'
        $cb.MinWidth = 340
        $cb.Add_Click({
            Set-MirrorEnabled -Url $this.Tag -Enabled ([bool]$this.IsChecked)
            Update-MirrorState
            if ($this.IsChecked) { Log "  ✓ 启用镜像 $($this.Tag)" } else { Log "  ✗ 停用镜像 $($this.Tag)" }
        })
        [void]$line.Children.Add($cb)

        if ($row.Kind -eq '自定义') {
            $btn = New-Object System.Windows.Controls.Button
            $btn.Content = '删除'
            $btn.Padding = '10,2'
            $btn.Margin = '14,0,0,0'
            $btn.Tag = $row.Url
            $btn.Add_Click({
                Remove-CustomMirror -Url $this.Tag
                Build-MirrorRows
                Update-MirrorState
                Log "  ✗ 已删除镜像 $($this.Tag)"
            })
            [void]$line.Children.Add($btn)
        }
        [void]$panel.Children.Add($line)
    }
}

$script:btnAddMirror.Add_Click({
    $err = Add-CustomMirror $script:txtNewMirror.Text
    if ($err) { Log "✗ $err"; return }
    $url = Normalize-MirrorUrl $script:txtNewMirror.Text
    $script:txtNewMirror.Text = ''
    Build-MirrorRows
    Update-MirrorState
    Log "✓ 已添加自定义镜像 $url（已写进 mirrors-user.txt）"
})

$script:txtNewMirror.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Enter) {
        $script:btnAddMirror.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
    }
})

Build-MirrorRows
Update-MirrorState
$enabled = @(Get-MirrorList)
Log "镜像源：启用 $($enabled.Count) 个 — $($enabled -join ', ')"

$script:lstAssets.Add_SelectionChanged({
    if ($script:SuppressAssetSel) { return }
    if ($script:lstAssets.SelectedIndex -ge 0 -and $script:lstAssets.SelectedIndex -lt $script:ShownAssets.Count) {
        $a = $script:ShownAssets[$script:lstAssets.SelectedIndex]
        $script:txtAsset.Text = $a.name
        $script:lblStatus.Text = "已选 $($a.name)  $([math]::Round($a.size/1MB,2)) MB"
    }
})

$script:LastListedTag = ''

function Show-AssetList {
    try {
        $repo = ConvertTo-RepoSlug $script:txtRepo.Text.Trim()
        if ($repo -notmatch '/') { throw "仓库格式应为 owner/repo，例如 l0ng-ai/openidea" }
        if ($repo -ne $script:txtRepo.Text.Trim()) { $script:txtRepo.Text = $repo }
        $tag = $script:txtTag.Text.Trim()
        if (-not $tag) { $tag = 'latest'; $script:txtTag.Text = 'latest' }
        Set-Busy $true
        Show-Loading -Title '正在获取文件列表…' -Sub "$repo @ $tag"
        Log "查询 $repo @ $tag"
        $rel = Get-GhRelease -Repository $repo -Tag $tag

        $script:Assets = @($rel.assets)
        $r = Update-AssetList
        $extra = ''
        if ($r.Hidden -gt 0) { $extra = "（只看 Windows，已隐藏 $($r.Hidden) 个其它系统文件）" }
        Log "版本 $($rel.tag_name)，共 $($script:Assets.Count) 个文件$extra"
        $script:Ranked = @()
        $script:LastListedTag = "$repo@$($rel.tag_name)"
        Hide-Loading
        Set-Busy $false
    } catch {
        Log "✗ $($_.Exception.Message)"
        Hide-Loading
        Set-Busy $false
    }
}

$script:btnList.Add_Click({ Show-AssetList })

# 从版本下拉里挑了一个版本 -> 自动刷新文件列表，不用再点「查看文件」
$script:txtTag.Add_DropDownClosed({
    try {
        $repo = ConvertTo-RepoSlug $script:txtRepo.Text.Trim()
        if ($repo -notmatch '/') { return }
        $tag = $script:txtTag.Text.Trim()
        if (-not $tag) { return }
        if ($script:LastListedTag -eq "$repo@$tag") { return }
        Log "· 版本切到 $tag，自动刷新文件列表"
        Show-AssetList
    } catch { }
})

$script:btnProbe.Add_Click({
    try {
        if ($script:Assets.Count -eq 0) {
            Log "还没拉取文件列表，先执行「查看文件」"
            $script:btnList.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
            return
        }
        $asset = Get-CurrentAsset
        $sec = 5
        try { $sec = [int]$script:txtProbe.Text } catch { }
        if ($sec -lt 2) { $sec = 2 }
        if ($sec -gt 30) { $sec = 30 }

        $url = $asset.browser_download_url
        $srcs = [System.Collections.Generic.List[object]]::new()
        $srcs.Add([pscustomobject]@{ Name = 'GitHub 直连'; Url = $url })
        foreach ($m in Get-MirrorList) {
            $srcs.Add([pscustomobject]@{ Name = ($m.TrimEnd('/') -replace '^https?://', ''); Url = "$m$url" })
        }
        $script:pb.Value = 0
        Start-Probe -Sources $srcs -Seconds $sec
    } catch {
        Log "✗ $($_.Exception.Message)"
    }
})

$script:btnVersions.Add_Click({ Show-VersionList })
$script:btnBranches.Add_Click({ Show-BranchList })

$script:chkOnlyOs.Add_Click({
    if ($script:Assets.Count -eq 0) { return }
    $r = Update-AssetList -KeepSelection
    if ($r.Hidden -gt 0) {
        Log "只看 Windows：显示 $($r.Shown) 个，隐藏 $($r.Hidden) 个其它系统文件"
    } else {
        Log "只看 Windows：显示 $($r.Shown) 个文件"
    }
})

$script:btnDownload.Add_Click({
    $sel = @($script:lstAssets.SelectedItems)
    if ($sel.Count -eq 0) {
        try { $one = Get-CurrentAsset; Start-DownloadBatch -Assets @($one) }
        catch { Log "✗ $($_.Exception.Message)" }
        return
    }
    $assets = @()
    foreach ($s in $sel) {
        # 列表项是「文件名 + 大小」字符串，按位置反查资产
        $i = $script:lstAssets.Items.IndexOf($s)
        if ($i -ge 0 -and $i -lt $script:ShownAssets.Count) { $assets += $script:ShownAssets[$i] }
    }
    Start-DownloadBatch -Assets $assets
})

$script:btnDownloadAll.Add_Click({
    if ($script:Assets.Count -eq 0) { Log "还没拉取文件列表，先执行「查看文件」"; return }
    $pat = $script:txtAsset.Text.Trim()
    if (-not $pat) { Start-DownloadBatch -Assets $script:Assets; return }

    $hits = @()
    foreach ($a in $script:Assets) {
        if ($a.name -like $pat) { $hits += $a; continue }
        if ($pat -notmatch '[*?\[]' -and $a.name -like "*$pat*") { $hits += $a }
    }
    if ($hits.Count -eq 0) { Log "✗ 没有文件名匹配「$pat」"; return }
    Start-DownloadBatch -Assets $hits
})

$script:btnFileDownload.Add_Click({ Start-FileDownload })

$script:btnPickFileOut.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择保存目录'
    if ($script:txtFileOut.Text -and (Test-Path -LiteralPath $script:txtFileOut.Text)) { $dlg.SelectedPath = $script:txtFileOut.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:txtFileOut.Text = $dlg.SelectedPath }
})

$script:btnFileOpenDir.Add_Click({
    if ($script:btnFileOpenDir.Tag -and (Test-Path -LiteralPath $script:btnFileOpenDir.Tag)) {
        Start-Process explorer.exe -ArgumentList "`"$($script:btnFileOpenDir.Tag)`""
    }
})

$script:btnGitAccel.Add_Click({ Set-GitAccel })
$script:btnGitAccelOff.Add_Click({ Set-GitAccel -Remove })

$script:btnCancel.Add_Click({
    if ($script:DownloadJob -and -not $script:DownloadJob.Proc.HasExited) {
        try { $script:DownloadJob.Proc.Kill() } catch { }
        Log "已取消下载"
    }
})

$script:btnClone.Add_Click({
    $mode = @('mirror', 'direct', 'auto')[$script:cmbAccel.SelectedIndex]
    if ($mode -eq 'auto') { $mode = 'mirror' }   # 先试镜像，失败由 Finish-Clone 回退
    Start-Clone -Mode $mode
})

$script:btnOpenDir.Add_Click({
    if ($script:btnOpenDir.Tag -and (Test-Path -LiteralPath $script:btnOpenDir.Tag)) {
        Start-Process explorer.exe -ArgumentList "`"$($script:btnOpenDir.Tag)`""
    }
})

$window.Add_Closed({
    try { Save-UiSettings } catch { }
    try { $script:ProbeTimer.Stop(); Cleanup-Probe } catch { }
    try { if ($script:DownloadJob) { $script:DownloadJob.Proc.Kill() } } catch { }
    try { if ($script:CloneJob) { $script:CloneJob.Proc.Kill() } } catch { }
})

# ============ 自检模式 ============
if ($script:AutoTest) {
    $script:txtAsset.Text = 'latest.json'
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds(1)
    $script:autoStep = 0
    $timer.Add_Tick({
        $script:autoStep++
        $timer = $script:autoTimer
        if ($script:autoStep -eq 1) {
            Log '【自检】触发「查看文件」'
            $script:btnList.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        }
        if ($script:autoStep -eq 5) {
            Log '【自检】触发「测速」'
            $timer.Stop()
            $script:btnProbe.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        }
    })
    $script:autoTimer = $timer
    $timer.Start()
}

# ---------- 自检：版本列表 ----------
if ($AutoVersions) {
    $script:tabs.SelectedIndex = 1
    $script:txtRepo.Text = 'l0ng-ai/openidea'
    $tv = New-Object System.Windows.Threading.DispatcherTimer
    $tv.Interval = [TimeSpan]::FromSeconds(1)
    $tv.Add_Tick({
        $script:autoVerTimer.Stop()
        Log '【自检】触发「版本列表」'
        $script:btnVersions.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        Log "【自检】下拉框条目数 = $($script:txtTag.Items.Count)，当前值 = $($script:txtTag.Text)"
        Schedule-Quit
    })
    $script:autoVerTimer = $tv
    $tv.Start()
}

# ---------- 自检：仓库单文件下载 ----------
if ($AutoFile) {
    $script:tabs.SelectedIndex = 2
    $script:txtFileRepo.Text = 'l0ng-ai/openidea'
    $script:txtFileRef.Text = 'HEAD'
    $script:txtFilePath.Text = 'package.json'
    $script:txtFileOut.Text = $AutoFile
    if (-not (Test-Path -LiteralPath $AutoFile)) { New-Item -ItemType Directory -Path $AutoFile -Force | Out-Null }
    $tf = New-Object System.Windows.Threading.DispatcherTimer
    $tf.Interval = [TimeSpan]::FromSeconds(1)
    $tf.Add_Tick({
        $script:autoFileTimer.Stop()
        Log '【自检】触发「下载这个文件」'
        $script:btnFileDownload.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
    })
    $script:autoFileTimer = $tf
    $tf.Start()
}

# ---------- 自检：批量下载 ----------
if ($AutoBatch) {
    $script:AutoBatch = $true
    $script:txtTag.Text = 'v0.1.56'
    $script:txtAsset.Text = '*.sig'
    $dir = Join-Path $env:TEMP 'ghdl-batch-test'
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script:txtOutDir.Text = $dir

    # 1s 后查文件列表，5s 后测速，测速结束由 Stop-Probe 分流到批量下载
    $script:autoStep = 0
    $tb = New-Object System.Windows.Threading.DispatcherTimer
    $tb.Interval = [TimeSpan]::FromSeconds(1)
    $tb.Add_Tick({
        $script:autoBatchTimer = $script:autoBatchTimer
        $script:autoStep++
        if ($script:autoStep -eq 1) {
            Log '【自检】触发「查看文件」'
            $script:btnList.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        }
        if ($script:autoStep -eq 2) {
            # 列表加载后会自动选中并回填匹配框，这里恢复成通配符
            $script:txtAsset.Text = '*.sig'
        }
        if ($script:autoStep -eq 4) {
            Log '【自检】触发「测速」'
            $script:autoBatchTimer.Stop()
            $script:AutoTest = $true
            $script:btnProbe.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        }
    })
    $script:autoBatchTimer = $tb
    $tb.Start()
}
# ---------- 自检：git 全局加速 ----------
if ($AutoGitAccel) {
    $script:tabs.SelectedIndex = 0
    $tga = New-Object System.Windows.Threading.DispatcherTimer
    $tga.Interval = [TimeSpan]::FromSeconds(1)
    $tga.Add_Tick({
        $script:autoGitTimer.Stop()
        Log '【自检】触发「写入 git 全局加速」'
        $script:btnGitAccel.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        Schedule-Quit
    })
    $script:autoGitTimer = $tga
    $tga.Start()
}
Log "gh-dl v$($script:Version) 就绪。镜像源：$((Get-MirrorList) -join ', ')"
Log "Git：$((Get-Command git.exe -ErrorAction SilentlyContinue).Source)"

if ($AutoClone -or $AutoCloneSparse) {
    $script:tabs.SelectedIndex = 0
    if ($AutoCloneSparse) {
        if (-not $AutoClone) { $AutoClone = Join-Path $env:TEMP 'ghdl-sparse-ui' }
        $script:chkSparse.IsChecked = $true
        $script:txtSparsePath.Text = $AutoCloneSparse
    }
    $script:txtCloneUrl.Text = 'l0ng-ai/openidea'
    $script:txtCloneDir.Text = $AutoClone
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromSeconds(1)
    $t.Add_Tick({
        $script:autoCloneTimer.Stop()
        Log '【自检】触发「开始克隆」'
        $script:btnClone.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
    })
    $script:autoCloneTimer = $t
    $t.Start()
}

$script:BootTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:BootTimer.Interval = [TimeSpan]::FromMilliseconds(520)
$script:BootTimer.Add_Tick({ $script:BootTimer.Stop(); Hide-Loading })
$script:BootTimer.Start()

if ($NoShow) {
    # 布局自检：窗口必须真正显示一次才会触发布局
    $window.Show()
    $window.UpdateLayout()
    $script:txtLog.AppendText("layout-probe`r`n")
    $names = 'txtRepo','txtTag','txtAsset','lstAssets','txtOutDir','txtProbe','btnList','btnPickOut',
             'btnProbe','btnDownload','btnDownloadAll','btnVersions','btnCancel','pb','lblStatus','tabs','btnOpenOut','chkOnlyOs',
             'txtFileRepo','txtFileRef','txtFilePath','txtFileOut','btnPickFileOut','btnFileDownload','btnFileOpenDir','pbFile','lblFileStatus',
             'txtCloneUrl','txtBranch','btnBranches','txtCloneDir','txtDepth','chkShallow','chkRecurse','cmbAccel','chkSparse','txtSparsePath','btnGitAccel','btnGitAccelOff',
             'btnPickClone','btnClone','btnOpenDir','pbClone','lblCloneStatus','txtLog','btnClear'
    $measure = {
        param($label)
        Write-Host "--- $label ---"
        foreach ($n in $names) {
            $c = $window.FindName($n)
            if ($null -eq $c) { Write-Host ("  {0,-14} 缺失" -f $n); continue }
            $w = [math]::Round($c.ActualWidth); $h = [math]::Round($c.ActualHeight)
            if ($w -gt 0 -and $h -gt 0) { Write-Host ("  {0,-14} {1,5} x {2}" -f $n, $w, $h) }
            else { Write-Host ("  {0,-14} 未布局（当前页不可见）" -f $n) }
        }
    }
    & $measure '克隆页'
    $script:tabs.SelectedIndex = 1
    $window.UpdateLayout()
    & $measure '下载页'
    $script:tabs.SelectedIndex = 2
    $window.UpdateLayout()
    & $measure '仓库文件页'
    Write-Host '界面构建完成，未显示窗口'
    $window.Close()
    exit 0
}

[void]$window.ShowDialog()
