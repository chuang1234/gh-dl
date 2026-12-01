# gh-dl v2.1.0 — GitHub downloader with mirror acceleration (Windows)

A tiny, dependency-free Windows tool that **speed-tests several GitHub mirror proxies in parallel** and then downloads a release asset or clones a repo through the fastest one. Direct GitHub access in mainland China often crawls at a few KB/s; through a working proxy it reaches ~10 MB/s.

- **GUI** (`启动-图形界面.bat`, WPF, three tabs) — release download, single-file download, clone
- **CLI** (`启动-命令行.bat`) — scriptable / batch

No installation. Requires only the built-in PowerShell 5.1 (PowerShell 7 is optional) and `curl.exe`. Git is needed only for cloning.

## What's new in v2.1.0

| Feature | GUI | CLI |
|---|---|---|
| Release picker — pulls the last 20 tags into an editable dropdown | ✔ | `-ListTags` |
| Batch download — queue every matching asset | ✔ multi-select / "download all matches" | `-All` |
| Resume — continue a half-downloaded file | ✔ automatic | `-Resume` |
| Single-file download from a repo (raw channel, no API) | ✔ "Repo file" tab | `-File` / `-Ref` |
| Sparse clone — fetch only a few subdirectories | ✔ | — |
| Global git acceleration — `url.insteadOf` for all clones | ✔ write / undo | — |
| SHA256 check against GitHub's published digest | ✔ | on by default, `-NoVerify` to skip |

Verification is intentionally lenient in v2: GitHub's `size` / `digest` metadata is not always consistent with the served bytes (measured: a `.sig` reported 428 bytes while the real file was 440, digest also mismatched), so a mismatch now warns and keeps the file. Use `-Strict` for the old fail-fast behaviour.

## GUI quick start

1. Unzip anywhere (avoid `C:\Program Files` — the log file needs write access).
2. Double-click `启动-图形界面.bat`.
3. **Download release**: `owner/repo` → *Versions* → *List files* → *Speed test* → *Download selected* / *Download all matches*.
4. **Repo file**: repo + ref (`HEAD` / branch / tag / commit) + path (`package.json`) → *Download this file*.
5. **Clone**: repo → target dir → *Clone*. Shallow clone is on by default; tick *only these directories* for `--filter=blob:none --sparse` + `sparse-checkout set`.

## CLI examples

```powershell
启动-命令行.bat -Repo l0ng-ai/openidea -List
启动-命令行.bat -Repo l0ng-ai/openidea -ListTags
启动-命令行.bat -Repo l0ng-ai/openidea -Asset "*x64-setup.exe"
启动-命令行.bat -Repo l0ng-ai/openidea -Asset "*.sig" -All
启动-命令行.bat -Repo l0ng-ai/openidea -Asset "*.msi" -Resume
启动-命令行.bat -Repo l0ng-ai/openidea -File package.json
启动-命令行.bat -Repo l0ng-ai/openidea -Ref v0.1.56 -File src/main.rs
启动-命令行.bat -Clone l0ng-ai/openidea -Depth 1
启动-命令行.bat -Url "https://github.com/owner/repo/releases/download/v1.0/x.zip"
```

## Self-check

Double-click `自检.bat` — a numbered menu (no typing needed):

```
1 layout   2 download   3 clone   4 batch   5 version list   6 repo file   7 git accel   8 CLI   0 exit
```

The window closes itself after each run and prints the log to the console.

## Notes

- Self-checks and downloads produce real traffic; items 2-6 actually hit the network.
- `.ps1` files open in Notepad when double-clicked on Windows — always start via the `.bat` files.
- Mirrors are third-party relays. Verify hashes for installers; use *direct* mode for security-sensitive code.
