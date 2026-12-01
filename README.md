# gh-dl v2.1.1 — GitHub 加速下载与克隆工具

两套入口，共用同一份镜像清单：

- **图形界面** `启动-图形界面.vbs`（无黑框）/ 备用 `gh-dl-ui.bat`：Release 下载 / 仓库单文件 / 克隆，三页签，双击即用
- **命令行** `gh-dl.bat`：批量、脚本化场景

## v2.1.1 相对 v1 新增了什么

| 能力 | 图形界面 | 命令行 |
|---|---|---|
| 版本下拉（拉最近 20 个 tag 直接选，不用手抄版本号） | ✔ 版本列表按钮 + 可编辑下拉框 | `-ListTags` |
| 批量下载（一个版本里多个文件排队下） | ✔ 列表多选 / 下载全部匹配 | `-All` |
| 断点续传（下了一半接着下，不重来） | ✔ 自动识别半截文件 | `-Resume` |
| 仓库单文件下载（raw 通道，不依赖 API） | ✔ 新增「下载仓库文件」页 | `-File` / `-Ref` |
| 稀疏克隆（大仓库只取几个子目录） | ✔ 「只取指定目录」 | —（用 GUI） |
| git 全局加速（一条配置让所有 clone 都走镜像） | ✔ 写入 / 撤销按钮 | —（用 GUI） |
| SHA256 校验（比对 GitHub 发布的 digest） | ✔ 完成后打印 | 默认校验，`-NoVerify` 跳过 |

校验策略在 v2 里放宽了一点：**GitHub 的 `size` / `digest` 字段并不总是和实际字节一致**（实测同一仓库的 `.sig` 元数据报 428 字节、实际 440 字节，SHA256 也对不上），
所以现在遇到不一致是「提示 + 保留文件」，不再直接判失败；想要旧行为加 `-Strict`。

解决的问题很具体：国内直连 GitHub 下 release 包只有**几 KB/s**，换镜像能到 **10 MB/s**；`git clone` 直连要 44 秒的仓库，走镜像 **3.5 秒**。

![img.png](img.png)

![img_1.png](img_1.png)

## 文件

| 文件 | 用途 |
|---|---|
| `启动-图形界面.vbs` | **图形界面入口（推荐）**，双击打开，不弹黑色命令行窗口 |
| `gh-dl-ui.bat` | 备用图形入口（VBS 被禁用时用），会带一个命令行窗口 |
| `gh-dl-ui.ps1` | 界面主程序（WPF） |
| `gh-dl.bat` / `gh-dl.ps1` | 命令行版本 |
| `selftest.ps1` / `自检.bat` | 自检入口，8 项菜单 |
| `mirrors.txt` | 镜像源清单，两边共用 |
| `.cache/` | 版本信息缓存，自动生成 |
| `gh-dl-ui.log` | 界面运行日志，每次启动清空 |

## 图形界面用法

双击 `启动-图形界面.vbs`（或备用的 `gh-dl-ui.bat`），三个标签页：**克隆仓库**（默认打开的第一个）→ **下载 Release** → **下载仓库文件**。

### 下载 Release 页

1. 填仓库 `owner/repo`（默认 `l0ng-ai/openidea`）
2. 版本留 `latest` 即可，也可点 **版本列表** 从下拉框挑一个具体 tag
3. 点 **查看文件**，列出全部 asset，同时按「文件名匹配」自动选中第一个命中的
4. 点 **测速**，直连与各镜像**并行**跑（不是一个个排队），结果按速度排序写进日志，
   最快的那条自动成为下载源
5. 点 **下载选中**（支持 Ctrl/Shift 多选），或点 **下载全部匹配** 把命中项全部排队下载；
   进度条与实时速度刷新，完成后打印大小与 SHA256；已下过的文件会跳过，下了一半的会续传

不想要测速就跳过第 4 步，直接用直连下（慢，但最稳）。

### 下载仓库文件页（第三个）

不想要 release，只想拿仓库里的某个源码/配置文件时用这页：

1. 仓库 `owner/repo`
2. 引用：`HEAD`（跟默认分支）、分支名、tag 或 commit 都行
3. 文件路径：仓库内相对路径，如 `package.json`、`src/main.rs`
4. 点 **下载这个文件**：走 `raw.githubusercontent.com` 的镜像通道，同样先测速再下，不需要 GitHub API

### 克隆仓库页（第一个，默认打开）

1. 地址可填 `owner/repo`，也可填完整 `https://github.com/...`
2. 分支留空用默认分支
3. 克隆到：默认 `~/source/repos`，目录名自动取仓库名
4. 浅克隆默认勾选、深度 1；需要完整历史就取消勾选
5. 加速方式三档：
   - **镜像加速（推荐）**：`https://gh-proxy.com/https://github.com/xxx.git`
   - **直连 GitHub**
   - **自动**：先镜像，失败自动清目录回退直连

6. **只取指定目录**（稀疏克隆）：勾上后填目录（多个用空格分隔，如 `apps/web docs`），
   等价于 `git clone --filter=blob:none --sparse` + `git sparse-checkout set`。
   实测 `l0ng-ai/openidea` 只取 `.github` 时 `.git` 只有 1.7 MB。
   注意 git 的 cone 模式总会带上仓库根目录的文件，但其他目录的内容不会下载。
7. **写入 git 全局加速**：在 `~/.gitconfig` 里加一条 `url.insteadOf`，
   之后任何 `git clone` / `fetch` / `pull` 都自动走镜像，不用再手动拼前缀；
   点 **撤销加速** 即可原样移除（只删自己写的那一节，不动其他配置）。

克隆过程实时显示阶段（服务端打包 / 接收对象 / 整理增量 / 检出工作区）、已接收 MB、速度与耗时，
进度条在能拿到百分比时显示确定进度。完成后可一键打开目录。
完成后判定不用退出码单一依据：5.1 下 `Start-Process -PassThru` 的 `ExitCode` 可能为空，
此时会实地校验 `.git` 与 `git rev-parse HEAD` 作为兜底，避免把成功误报成失败。

## 环境要求（重要）

**不需要 PowerShell 7**。Windows 自带的 PowerShell 5.1 就能跑，`.bat` 启动器会自动选择：

1. `where pwsh` 命中 → 用 PowerShell 7
2. 否则用 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`（5.1）

所以只要你的机器有 Windows，双击 `.bat` 就能开，不用装任何东西。
另外需要：系统自带 `curl.exe`（Win10 1803 之后都有）、`git.exe`（克隆功能才需要）。

### 为兼容 5.1 做的处理（改代码时别破坏）

- **两个 `.ps1` 必须存为 UTF-8 with BOM**：5.1 读无 BOM 的 UTF-8 会把中文变乱码。
- **`.bat` 必须纯 ASCII**：`chcp 65001` 下 cmd 解析含中文的批处理会错位报 `'xx' 不是内部或外部命令`。
- **不能用 `Get-FileHash`**：5.1 没有该命令，已改用 `[System.Security.Cryptography.SHA256]` 自实现 `Get-Sha256`。
- **显式设 TLS 1.2**：5.1 默认协议较老，访问 GitHub API 会失败。
- **API 走镜像优先**：5.1 直连 `api.github.com` 常常卡满 30 秒才失败。
- **进度读取只取 err 文件尾部 3KB** 并解析 `--progress` 输出；不要改成递归扫描整个 `.git`，
  在杀毒软件边写边扫时会把 UI 线程卡住。
- **进度回调里的异常只记日志、不立刻停表**，避免一次偶发异常让界面失去响应。

## 命令行

双击 `启动-命令行.bat`（即 `gh-dl.bat`）不带参数时，进入**编号菜单**：列文件 / 列版本 / 下载（匹配名或全部匹配）/ 测速 / 下载仓库单文件 / 克隆仓库 / 直链下载 / 打开 README / 看镜像源 / 退出。菜单会记住上次填的仓库名，回车即沿用。下面是不带菜单时的参数写法。用法

```powershell
gh-dl.bat -Repo l0ng-ai/openidea -List
gh-dl.bat -Repo l0ng-ai/openidea -Asset "*x64-setup.exe"
gh-dl.bat -Repo l0ng-ai/openidea -Tag v0.1.56 -Asset "*.msi" -OutDir D:\pkg
gh-dl.bat -Repo l0ng-ai/openidea -Asset "*x64-setup.exe" -ProbeOnly
gh-dl.bat -Url "https://github.com/owner/repo/releases/download/v1.0/x.zip"
```

## 三个真实踩过的坑（已在代码里处理）

1. **GitHub API 限流**：未登录按 IP 计 60 次/小时，国内共用出口极易打满，实测已撞过一次。
   处理：本地缓存（30 分钟）→ 直连 API → 镜像代理 API → 过期缓存，四级回退。
2. **镜像站对 git 协议的支持要实测**：很多"加速列表"里的站只代理下载，不支持 `git clone`。
   本项目只保留实测支持 git 协议且速度快的源（`gh-proxy.com`）。
3. **单元素数组的坑**：`(Get-MirrorList)[0]` 在清单只有一个源时会取到字符串首字符 `h`，
   拼出 `hhttps://` 导致 clone 报 `remote-hhttps`。已改为 `@(Get-MirrorList)[0]`。
4. **`.bat` 会开出两个窗口**：`where pwsh` 失败会把 errorlevel 留成 1，而 `start` 成功时
   **不会**把它重置为 0，于是后面 `if not errorlevel 1` 判断为假，前台回退分支也跑了一遍，
   同一份界面被启动两次（两个一模一样的窗口）。处理：启动前先 `verify >nul 2>&1` 清零，
   另外脚本里加了命名互斥量做单实例，重复双击只留第一个窗口。

## 关于限流、镜像与安全

```powershell
# 提升 API 配额（无任何权限勾选即可，仅用于提额度）
[Environment]::SetEnvironmentVariable("GITHUB_TOKEN","ghp_xxxx","User")
```

编辑 `mirrors.txt` 加源，一行一个、以 `/` 结尾。**别信网上的推荐列表**，脚本每次都实测。

2026-12-01 在本机逐项实测，判定标准是「资产字节数与官方完全一致」+「`git ls-remote` 返回的 HEAD
与官方一致」，只有同时过关才写进清单：

| 镜像 | 资产下载 | 代理 API | git 协议 | 6MB 实测速度 |
|---|---|---|---|---|
| `gh-proxy.org` | ✔ | ✔ | ✔ 1.5s | 2.71 MB/s |
| `gh-proxy.com` | ✔ | ✔ | ✔ 3.3s | 0.28 MB/s（另一时段测到 4.5 MB/s） |
| `github-proxy.lixxing.top` | ✔ | ✘ | ✔ 2.4s | 1.88 MB/s |
| `ghm.078465.xyz` | ✔ | ✔ | ✔ 2.0s | 1.79 MB/s |

落选的按原因分三类，`mirrors.txt` 里逐条记录了：

- **连不通**：`ghfast.top`、`ghproxy.net`、`gh.llkk.cc`、`github.moeyy.xyz`、`mirror.ghproxy.com`（连接超时）
- **返回网页而非文件**：`ghproxy.cfd`、`ghproxy.link`、`mirror.ghproxy.cn`、`gh-proxy.net`、
  `github.akams.cn`、`moeyy.cn/gh-proxy` —— 这些是网页工具，不支持前缀拼接，拼上去只会拿到 HTML
- **证书/网关错误**：`ghproxy.cc`（证书域名不匹配）、`ghproxy.homeboyc.cn`（403）、`gh.ddlc.top`（429）


镜像站是第三方中转。安装程序、可执行文件建议下载后核对哈希；仓库代码请留意镜像可能存在的
滞后或篡改风险，对安全敏感的代码优先直连。

## 自检（不用敲命令）

**双击 `自检.bat`，出菜单，按数字选。** 不需要记参数，也不需要开 PowerShell 窗口。

```
1  布局自检      （三个页签的控件尺寸，不联网）
2  下载自检      （列表 → 测速 → 下载 → 校验，约 10-30 秒）
3  克隆自检      （镜像浅克隆一个测试仓库，约 20-40 秒）
4  批量自检      （排队下载 18 个 *.sig 小文件）
5  版本列表自检  （拉 20 个版本填进下拉框）
6  仓库文件自检  （raw 通道下载单个源码文件）
7  git 加速自检  （写临时 git 配置，不动真实 ~/.gitconfig）
8  命令行版自检  （-ListTags / -File / -List）
0  退出
```

菜单跑完会把 `gh-dl-ui.log` 的内容直接打到屏幕上，界面窗口执行完 2 秒后自动关闭。

### 为什么不能直接双击 `.ps1`

Windows 默认把 `.ps1` 关联到记事本，**双击只会打开文本，不会执行**——这是无数人第一次
用 PowerShell 脚本时的困惑。加上系统默认的脚本执行策略（Restricted）会进一步拦截，
所以本工具所有入口都是 `.bat`，由 `.bat` 用 `powershell -File` 正确调起脚本。

如果确实想手敲命令，必须显式带解释器和参数（不能写 `.\gh-dl-ui.ps1`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\gh-dl-ui.ps1 -NoShow
powershell -NoProfile -ExecutionPolicy Bypass -File .\gh-dl-ui.ps1 -AutoTest -AutoQuit
powershell -NoProfile -ExecutionPolicy Bypass -File .\gh-dl-ui.ps1 -AutoClone D:\tmp\clonetest -AutoQuit
```

`-AutoQuit` 是自检专用开关：流程跑完后自动关窗，方便批处理/脚本里无人值守调用。
v2 另加了 `-AutoBatch` / `-AutoVersions` / `-AutoFile <目录>` / `-AutoCloneSparse <目录>` / `-AutoGitAccel`，
供 `自检.bat` 的 4-7 项直接调用。

也可以直接给 `自检.bat` 传序号跳过菜单，便于批量调用：`自检.bat 2`、`自检.bat 3`。

依赖系统自带 `curl.exe` 与 `git.exe`，无需额外安装；只读 GitHub，不改系统配置。
`-AutoTest` / `-AutoClone` 会真的下载和克隆（产生实际流量与磁盘占用），介意请手动点按钮测试。
