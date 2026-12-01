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
$script:Version = '2.1.1'
$script:MirrorFile = Join-Path $scriptDir 'mirrors.txt'
$script:CacheDir = Join-Path $scriptDir '.cache'
$script:LogFile = Join-Path $scriptDir 'gh-dl-ui.log'
try { Remove-Item -LiteralPath $script:LogFile -Force -ErrorAction SilentlyContinue } catch { }

# 单实例：重复双击时只让第一个窗口起来，避免开出多个一模一样的界面
if (-not ($AutoTest -or $AutoClone -or $AutoFile -or $AutoVersions -or $AutoBatch -or $AutoCloneSparse -or $AutoGitAccel)) {
    try {
        $script:SingleMutex = New-Object System.Threading.Mutex($false, 'Local\gh-dl-ui-single')
        if (-not $script:SingleMutex.WaitOne(0)) { exit 0 }
    } catch { }
}

# ============ 基础逻辑 ============
function Get-MirrorList {
    $def = @('https://gh-proxy.com/', 'https://ghfast.top/', 'https://ghproxy.net/')
    if (Test-Path -LiteralPath $script:MirrorFile) {
        $m = Get-Content -LiteralPath $script:MirrorFile -Encoding UTF8 |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith('#') -and $_ -match '^https?://' }
        if ($m) { $def = $m }
    }
    return ($def | ForEach-Object { if ($_ -match '/$') { $_ } else { "$_/" } })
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
    foreach ($u in $uris) {
        try { $rel = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20; break }
        catch { $err = $_.Exception.Message }
    }

    if (-not $rel -and $Tag -eq 'latest') {
        $base2 = "https://api.github.com/repos/$Repository/releases?per_page=10"
        $uris2 = @()
        foreach ($m in $mirrors) { $uris2 += "$m$base2" }
        $uris2 += $base2
        foreach ($u in $uris2) {
            try {
                $all = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20
                if ($all -and $all.Count -gt 0) { $rel = $all[0]; break }
            } catch { $err = $_.Exception.Message }
        }
    }

    if (-not $rel) {
        if (Test-Path -LiteralPath $cachePath) {
            Log "  GitHub API 不可用，改用旧缓存"
            return (Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8 | ConvertFrom-Json).release
        }
        if ($err -match 'rate limit') {
            throw "GitHub API 被限流（按 IP 计数）。可设置环境变量 GITHUB_TOKEN 提额，或改用「克隆」页或直接填下载链接。"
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

# ============ 界面 ============
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="GitHub 下载器 · gh-dl v2.1.1" Height="700" Width="960"
        WindowStartupLocation="CenterScreen" Background="#F3F4F6"
        FontFamily="Microsoft YaHei UI" FontSize="13" MinWidth="860" MinHeight="620">
  <Grid Margin="14">
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="10"/>
      <RowDefinition Height="190"/>
    </Grid.RowDefinitions>

    <Border Grid.Row="0" Background="White" CornerRadius="10" BorderBrush="#E3E6EB" BorderThickness="1">
      <TabControl x:Name="tabs" Background="Transparent" BorderThickness="0" Margin="8">
        <TabItem Header="  克隆仓库  ">
          <Grid Margin="16,16,16,12">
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
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库地址" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtCloneUrl" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5"
                     Text="l0ng-ai/openidea"/>
            <TextBlock Grid.Row="1" Grid.Column="1" Text="支持 owner/repo，或完整 https 地址" Foreground="#8A8F99" Margin="0,0,0,9"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="分支" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtBranch" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5"/>
            <TextBlock Grid.Row="2" Grid.Column="1" Text="留空用默认分支" Foreground="#8A8F99" Margin="8,0,0,9" Visibility="Collapsed"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="克隆到" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtCloneDir" Grid.Row="3" Grid.Column="1" Margin="0,0,0,9" Padding="6,5"/>
            <Button x:Name="btnPickClone" Grid.Row="3" Grid.Column="2" Content="浏览" Padding="14,5" Margin="8,0,0,9"/>

            <StackPanel Grid.Row="4" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <CheckBox x:Name="chkShallow" Content="浅克隆" VerticalAlignment="Center" IsChecked="True"/>
              <TextBox x:Name="txtDepth" Width="52" Margin="8,0,6,0" Padding="6,5" Text="1"/>
              <TextBlock Text="层" VerticalAlignment="Center"/>
              <CheckBox x:Name="chkRecurse" Content="包含子模块" VerticalAlignment="Center" Margin="20,0,0,0"/>
            </StackPanel>

            <StackPanel Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <TextBlock Text="加速方式" VerticalAlignment="Center"/>
              <ComboBox x:Name="cmbAccel" Width="230" Margin="10,0,0,0" Padding="6,4">
                <ComboBoxItem Content="镜像加速（推荐）" IsSelected="True"/>
                <ComboBoxItem Content="直连 GitHub"/>
                <ComboBoxItem Content="自动（镜像失败回退直连）"/>
              </ComboBox>
            </StackPanel>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <CheckBox x:Name="chkSparse" Content="只取指定目录" VerticalAlignment="Center"
                        ToolTip="sparse-checkout：只检出这几个目录，大仓库能省一大半时间"/>
              <TextBox x:Name="txtSparsePath" Width="320" Margin="8,0,8,0" Padding="6,5"
                       ToolTip="多个目录用空格分隔，例如 apps/web docs"/>
            </StackPanel>

            <StackPanel Grid.Row="7" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnClone" Content="开始克隆" Padding="18,6" Margin="0,0,8,0" FontWeight="Bold"/>
              <Button x:Name="btnOpenDir" Content="打开目录" Padding="14,6" Margin="0,0,8,0" IsEnabled="False"/>
              <Button x:Name="btnGitAccel" Content="写入 git 全局加速" Padding="12,6" Margin="16,0,8,0"
                      ToolTip="在 ~/.gitconfig 里加 url.insteadOf，让所有 git clone/fetch 都自动走镜像"/>
              <Button x:Name="btnGitAccelOff" Content="撤销加速" Padding="12,6" Margin="0,0,8,0"/>
            </StackPanel>

            <StackPanel Grid.Row="8" Grid.Column="0" Grid.ColumnSpan="3">
              <ProgressBar x:Name="pbClone" Height="18" Minimum="0" Maximum="100" Value="0"
                           Background="#EAEDF2" Foreground="#2F7CF6" Margin="0,0,0,8"/>
              <TextBlock x:Name="lblCloneStatus" Text="待开始" Foreground="#5A6069" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>
        </TabItem>

        <TabItem Header="  下载 Release  ">
          <Grid Margin="16,16,16,12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="86"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="118"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtRepo" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5" Text="l0ng-ai/openidea"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="版本" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <ComboBox x:Name="txtTag" Grid.Row="1" Grid.Column="1" Margin="0,0,8,9" Padding="6,5"
                      IsEditable="True" Text="latest" ToolTip="可直接填 latest 或具体版本号，也可点右侧「版本列表」挑选"/>
            <Button x:Name="btnVersions" Grid.Row="1" Grid.Column="2" Content="版本列表" Padding="14,5" Margin="0,0,0,9"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="文件名匹配" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtAsset" Grid.Row="2" Grid.Column="1" Margin="0,0,0,9" Padding="6,5" Text="*x64-setup.exe"/>
            <Button x:Name="btnList" Grid.Row="2" Grid.Column="2" Content="查看文件" Padding="14,5" Margin="8,0,0,9"/>

            <ListBox x:Name="lstAssets" Grid.Row="3" Grid.Column="0" Grid.ColumnSpan="3" Height="112"
                     Margin="0,0,0,10" FontFamily="Consolas" SelectionMode="Extended"
                     ToolTip="按住 Ctrl / Shift 可多选，然后点「下载选中」批量下载"/>

            <TextBlock Grid.Row="4" Grid.Column="0" Text="保存目录" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtOutDir" Grid.Row="4" Grid.Column="1" Margin="0,0,0,9" Padding="6,5"/>
            <Button x:Name="btnPickOut" Grid.Row="4" Grid.Column="2" Content="浏览" Padding="14,5" Margin="8,0,0,9"/>

            <StackPanel Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <TextBlock Text="测速时长" VerticalAlignment="Center"/>
              <TextBox x:Name="txtProbe" Width="52" Margin="8,0,6,0" Padding="6,5" Text="5"/>
              <TextBlock Text="秒" VerticalAlignment="Center"/>
              <TextBlock Text="（直连与各镜像并行测速，挑最快的那个）" Foreground="#8A8F99" Margin="16,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnProbe" Content="测速" Padding="18,6" Margin="0,0,8,0"/>
              <Button x:Name="btnDownload" Content="下载选中" Padding="18,6" Margin="0,0,8,0" FontWeight="Bold"/>
              <Button x:Name="btnDownloadAll" Content="下载全部匹配" Padding="14,6" Margin="0,0,8,0"
                      ToolTip="把「文件名匹配」命中的文件全部排队下载"/>
              <Button x:Name="btnCancel" Content="取消" Padding="14,6" Margin="0,0,8,0" IsEnabled="False"/>
            </StackPanel>

            <ProgressBar x:Name="pb" Grid.Row="7" Grid.Column="0" Grid.ColumnSpan="3" Height="18"
                         Minimum="0" Maximum="100" Value="0" Background="#EAEDF2" Foreground="#2F7CF6" Margin="0,0,0,8"/>

            <TextBlock x:Name="lblStatus" Grid.Row="8" Grid.Column="0" Grid.ColumnSpan="3"
                       Text="待开始" Foreground="#5A6069" TextWrapping="Wrap"/>
          </Grid>
        </TabItem>

        <TabItem Header="  下载仓库文件  ">
          <Grid Margin="16,16,16,12">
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
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="仓库" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtFileRepo" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5"
                     Text="l0ng-ai/openidea"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="引用" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtFileRef" Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5"
                     Text="HEAD" ToolTip="分支 / tag / commit，留 HEAD 表示跟仓库默认分支"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="文件路径" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtFilePath" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,9" Padding="6,5"
                     Text="package.json" ToolTip="仓库内的相对路径，如 src/main.rs"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="保存到" VerticalAlignment="Center" Margin="0,0,0,9"/>
            <TextBox x:Name="txtFileOut" Grid.Row="3" Grid.Column="1" Margin="0,0,0,9" Padding="6,5"/>
            <Button x:Name="btnPickFileOut" Grid.Row="3" Grid.Column="2" Content="浏览" Padding="14,5" Margin="8,0,0,9"/>

            <StackPanel Grid.Row="4" Grid.Column="0" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,0,0,10">
              <Button x:Name="btnFileDownload" Content="下载这个文件" Padding="18,6" Margin="0,0,8,0" FontWeight="Bold"/>
              <Button x:Name="btnFileOpenDir" Content="打开目录" Padding="14,6" Margin="0,0,8,0" IsEnabled="False"/>
            </StackPanel>

            <TextBlock Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="3" Foreground="#8A8F99" Margin="0,0,0,8" TextWrapping="Wrap"
                       Text="走 raw.githubusercontent.com 的镜像通道，不依赖 GitHub API，适合随手取仓库里的单个源码 / 配置文件。"/>

            <StackPanel Grid.Row="6" Grid.Column="0" Grid.ColumnSpan="3">
              <ProgressBar x:Name="pbFile" Height="18" Minimum="0" Maximum="100" Value="0"
                           Background="#EAEDF2" Foreground="#2F7CF6" Margin="0,0,0,8"/>
              <TextBlock x:Name="lblFileStatus" Text="待开始" Foreground="#5A6069" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>
        </TabItem>
      </TabControl>
    </Border>

    <Border Grid.Row="2" Background="White" CornerRadius="10" BorderBrush="#E3E6EB" BorderThickness="1">
      <Grid Margin="12,8,12,10">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,6">
          <TextBlock Text="运行日志" FontWeight="Bold" VerticalAlignment="Center"/>
          <Button x:Name="btnClear" Content="清空" Padding="12,3" Margin="12,0,0,0" HorizontalAlignment="Left"/>
        </StackPanel>
        <TextBox x:Name="txtLog" Grid.Row="1" IsReadOnly="True" FontFamily="Consolas" FontSize="12"
                 Background="#FAFBFC" BorderBrush="#E3E6EB" VerticalScrollBarVisibility="Auto"
                 TextWrapping="Wrap" Padding="8,6"/>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

# ============ 加载 XAML ============
$reader = [System.Xml.XmlNodeReader]::new($xaml)
$window = [System.Windows.Markup.XamlReader]::Load($reader)

# 绑定控件
foreach ($n in 'txtRepo','txtTag','txtAsset','lstAssets','txtOutDir','txtProbe','btnList','btnPickOut',
              'btnProbe','btnDownload','btnDownloadAll','btnCancel','pb','lblStatus','tabs','btnVersions',
              'txtFileRepo','txtFileRef','txtFilePath','txtFileOut','btnPickFileOut','btnFileDownload','btnFileOpenDir','pbFile','lblFileStatus',
              'txtCloneUrl','txtBranch','txtCloneDir','txtDepth','chkShallow','chkRecurse','cmbAccel','chkSparse','txtSparsePath','btnGitAccel','btnGitAccelOff',
              'btnPickClone','btnClone','btnOpenDir','pbClone','lblCloneStatus',
              'txtLog','btnClear') {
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
    foreach ($b in 'btnList','btnProbe','btnDownload','btnDownloadAll','btnVersions','btnFileDownload','btnClone','btnGitAccel','btnGitAccelOff') {
        (Get-Variable -Name $b -Scope Script).Value.IsEnabled = -not $Busy
    }
    $script:btnCancel.IsEnabled = $Busy
}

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
    return $script:Assets[$idx]
}

$script:DlTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DlTimer.Interval = [TimeSpan]::FromMilliseconds(400)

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
        Log "未测速，使用直连（慢的话建议先点「测速」）"
        $srcUrl = $url; $srcName = 'GitHub 直连'
    } else {
        $best = $script:Ranked[0]; $srcUrl = $best.Url; $srcName = $best.Name
    }

    # 已下过 / 下了一半：能续就续，完整的直接跳过
    $resume = ''
    if (Test-Path -LiteralPath $dst) {
        $have = (Get-Item -LiteralPath $dst).Length
        if ($asset.size -gt 0 -and $have -eq $asset.size) {
            Log "✓ 已存在且大小一致，跳过：$($asset.name)"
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

    try { $url = ConvertTo-GitUrl -Input_ $raw -Mode $Mode } catch { Log "✗ $($_.Exception.Message)"; return }
    $git = Get-GitExe

    $depth = $script:txtDepth.Text.Trim()
    if ($script:chkShallow.IsChecked -and -not $depth) { $depth = '1' }

    $argStr = "clone --progress"
    if ($script:chkShallow.IsChecked) { $argStr += " --depth $depth" }
    $branch = $script:txtBranch.Text.Trim()
    if ($branch) { $argStr += " -b `"$branch`"" }
    if ($script:chkRecurse.IsChecked) { $argStr += " --recurse-submodules" }

    # 只取指定目录：要配套 --filter=blob:none --sparse，克隆完再 sparse-checkout set
    $sparsePaths = ''
    if ($script:chkSparse.IsChecked) {
        $sparsePaths = $script:txtSparsePath.Text.Trim()
        if (-not $sparsePaths) { Log "✗ 勾了「只取指定目录」但没填目录，例如 apps/web"; return }
        $argStr += " --filter=blob:none --sparse"
        Log "  稀疏克隆目录：$sparsePaths"
    }
    $argStr += " `"$url`" `"$dest`""

    $errFile = Join-Path $env:TEMP ("ghdl-clone-err-{0}.log" -f [guid]::NewGuid().ToString('N').Substring(0,8))
    Log "克隆 → $dest"
    Log "  源: $url"

    $p = Start-Process -FilePath $git -ArgumentList $argStr -PassThru -WindowStyle Hidden `
        -RedirectStandardError $errFile -RedirectStandardOutput ([IO.Path]::ChangeExtension($errFile, '.out'))

    $script:CloneJob = [pscustomobject]@{
        Proc = $p; Dest = $dest; ErrFile = $errFile; Url = $url
        Start = Get-Date; Mode = $Mode; Raw = $raw; IsRetry = $IsRetry.IsPresent; Sparse = $sparsePaths
        LastSize = 0; LastTick = Get-Date
    }
    $script:pbClone.IsIndeterminate = $true
    $script:CloneTimer.Start()
    Set-Busy $true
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
    $dt = [math]::Max(($now - $j.LastTick).TotalSeconds, 0.01)
    $speed = ([double]$mb - $j.LastSize) / $dt
    if ($speed -lt 0) { $speed = 0 }
    $j.LastSize = [double]$mb; $j.LastTick = $now
    $elapsed = [math]::Round(($now - $j.Start).TotalSeconds, 1)

    if ($j.Proc.HasExited) { Finish-Clone } else {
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
            Log "  设置稀疏检出：$($j.Sparse)"
            $spArgs = @('-C', $j.Dest, 'sparse-checkout', 'set') + @($j.Sparse -split '\s+')
            & $git2 @spArgs 2>&1 | ForEach-Object { if ("$_".Trim()) { Log "  $_" } }
            if ($LASTEXITCODE -eq 0) { Log "✓ 稀疏检出完成（只检出这些目录）" }
            else { Log "✗ sparse-checkout 失败（exit $LASTEXITCODE），仓库仍可当完整仓库用" }
        }
        $script:pbClone.Value = 100
        $script:lblCloneStatus.Text = "完成：$($j.Dest)"
        Log "✓ 克隆完成 $($j.Dest)"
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
function Show-VersionList {
    $repo = $script:txtRepo.Text.Trim()
    if ($repo -notmatch '/') { Log "✗ 仓库格式应为 owner/repo"; return }

    Set-Busy $true
    Log "查询最近版本：$repo"
    try {
        $headers = @{ 'User-Agent' = 'gh-dl-ui'; 'Accept' = 'application/vnd.github+json' }
        if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "token $($env:GITHUB_TOKEN)" }
        $base = "https://api.github.com/repos/$repo/releases?per_page=20"
        $uris = @(); foreach ($m in Get-MirrorList) { $uris += "$m$base" }; $uris += $base

        $all = $null; $err = ''
        foreach ($u in $uris) {
            try { $all = Invoke-RestMethod -Uri $u -Headers $headers -TimeoutSec 20; break }
            catch { $err = $_.Exception.Message }
        }
        if (-not $all) { throw $err }
        if (-not ($all -is [array])) { $all = @($all) }

        $cur = $script:txtTag.Text.Trim()
        $script:txtTag.Items.Clear()
        foreach ($r in $all) { [void]$script:txtTag.Items.Add($r.tag_name) }
        if ($cur) { $script:txtTag.Text = $cur } elseif ($all.Count -gt 0) { $script:txtTag.Text = $all[0].tag_name }

        Log "共 $($all.Count) 个版本：$(($all | ForEach-Object { $_.tag_name }) -join '  ')"
        Log "点下拉框选一个版本，再点「查看文件」即可"
    } catch {
        Log "✗ 获取版本列表失败：$($_.Exception.Message)"
    } finally { Set-Busy $false }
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

$script:btnPickOut.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择保存目录'
    if ($script:txtOutDir.Text -and (Test-Path -LiteralPath $script:txtOutDir.Text)) { $dlg.SelectedPath = $script:txtOutDir.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:txtOutDir.Text = $dlg.SelectedPath }
})

$script:btnPickClone.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择克隆到哪个目录'
    if ($script:txtCloneDir.Text -and (Test-Path -LiteralPath $script:txtCloneDir.Text)) { $dlg.SelectedPath = $script:txtCloneDir.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:txtCloneDir.Text = $dlg.SelectedPath }
})

$script:btnClear.Add_Click({ $script:txtLog.Clear() })

$script:lstAssets.Add_SelectionChanged({
    if ($script:lstAssets.SelectedIndex -ge 0 -and $script:lstAssets.SelectedIndex -lt $script:Assets.Count) {
        $a = $script:Assets[$script:lstAssets.SelectedIndex]
        $script:txtAsset.Text = $a.name
        $script:lblStatus.Text = "已选 $($a.name)  $([math]::Round($a.size/1MB,2)) MB"
    }
})

$script:btnList.Add_Click({
    try {
        $repo = $script:txtRepo.Text.Trim()
        if ($repo -notmatch '/') { throw "仓库格式应为 owner/repo，例如 l0ng-ai/openidea" }
        Set-Busy $true
        Log "查询 $repo @ $($script:txtTag.Text.Trim())"
        $rel = Get-GhRelease -Repository $repo -Tag $script:txtTag.Text.Trim()

        $script:Assets = @($rel.assets)
        $script:lstAssets.Items.Clear()
        foreach ($a in $script:Assets) {
            [void]$script:lstAssets.Items.Add(("{0,-54} {1,8:N2} MB" -f $a.name, ($a.size / 1MB)))
        }
        Log "版本 $($rel.tag_name)，共 $($script:Assets.Count) 个文件"

        # 按匹配框自动选第一个命中的
        $pat = $script:txtAsset.Text.Trim()
        $hit = -1
        for ($i = 0; $i -lt $script:Assets.Count; $i++) {
            if ($pat -and $script:Assets[$i].name -like $pat) { $hit = $i; break }
        }
        if ($hit -ge 0) {
            $script:lstAssets.SelectedIndex = $hit
        } elseif ($script:Assets.Count -gt 0) {
            $script:lstAssets.SelectedIndex = 0
        }
        $script:Ranked = @()
        Set-Busy $false
    } catch {
        Log "✗ $($_.Exception.Message)"
        Set-Busy $false
    }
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
        if ($i -ge 0 -and $i -lt $script:Assets.Count) { $assets += $script:Assets[$i] }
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

if ($NoShow) {
    # 布局自检：窗口必须真正显示一次才会触发布局
    $window.Show()
    $window.UpdateLayout()
    $script:txtLog.AppendText("layout-probe`r`n")
    $names = 'txtRepo','txtTag','txtAsset','lstAssets','txtOutDir','txtProbe','btnList','btnPickOut',
             'btnProbe','btnDownload','btnDownloadAll','btnVersions','btnCancel','pb','lblStatus','tabs',
             'txtFileRepo','txtFileRef','txtFilePath','txtFileOut','btnPickFileOut','btnFileDownload','btnFileOpenDir','pbFile','lblFileStatus',
             'txtCloneUrl','txtBranch','txtCloneDir','txtDepth','chkShallow','chkRecurse','cmbAccel','chkSparse','txtSparsePath','btnGitAccel','btnGitAccelOff',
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
