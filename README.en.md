# gh-dl v2.4.10 — GitHub downloader

## Removed in v2.4.10: "write global git acceleration"

- Both buttons and the underlying `url.insteadOf` logic are gone; the tool no longer touches `~/.gitconfig`.
- Why: the tool never needed it — downloads and clones build the mirror prefix themselves. Its only effect was making *other* git commands go through the mirror, at the cost of proxying **push** as well (mirrors are read-only, so pushes fail with `No anonymous write access` and a mirror-host login prompt appears).
- Existing users: the old entry may still sit in your `~/.gitconfig`; remove it with
  `git config --global --unset-all url.https://gh-proxy.com/https://github.com/.insteadof`.

## New in v2.4.9: branch picker

- The branch field is no longer type-only. `List branches` next to it runs `git ls-remote --symref <url> HEAD refs/heads/*`, fetching every branch and the remote default branch in one request (through the mirror prefix, so no GitHub API quota is used).
- `l0ng-ai/openidea` has **1287 branches**, so instead of stuffing them into the ComboBox the app opens a picker window: type `java` / `feat` / `fix` in the search box to filter live (virtualized list, capped at 600 shown with a `matched N / total M` label), the default branch is listed first and preselected, and double-click or `Use this branch` fills it in.
- Leaving the field empty means the remote default branch; branches you pick are remembered in the dropdown (12 most recent, newest first).
- With acceleration set to `Direct`, only github.com is queried; otherwise mirrors are tried in order and the error (including HTTP 429) is reported if all fail.

## Fixed in v2.4.8: "only these directories" never took effect

- Symptom: with `Only these directories` checked and `java` filled in, the clone reported `✓ done` but the working tree held only the root-level files; the `java` folder never appeared.
- Two causes: ① the clone job object had no `Sparse` field, so `if ($j.Sparse)` in `Update-Clone` was always `$null` and the `git sparse-checkout set` step never ran (`--sparse` only leaves the repo in its initial "root files only" state); ② even when it runs, git does not complain about a nonexistent path, so the program could not tell success from a typo.
- Now `Sparse` is passed as a parameter into the job (including the mirror-retry path); after `sparse-checkout set` every requested directory is verified with `Test-Path`, and a missing one produces an explicit error listing the repo's top-level entries, with the closing line changed to `! clone finished but sparse directories are missing`.
- Multiple directories are accepted, separated by spaces or commas: `java docs apps/web`.
- Note: in cone mode root-level files are always kept — that is git's behaviour; only subdirectories are filtered.
## Improved in v2.4.7: version list now drives the asset list

- Clicking `Version list` fetches the 20 recent tags and then loads the asset list for the current version right away, so the extra `View files` click is gone.
- Picking a different version in the `Version` dropdown refreshes the asset list automatically (hooked on dropdown close, so programmatic text changes do not retrigger it); the log prints `version switched to xxx, refreshing`. The same repo@tag is never fetched twice.
- An empty version field means `latest`.
- The `View files` logic is extracted into a `Show-AssetList` function shared by the button, the version switch and the version list.
## New in v2.4.6: remember last input + platform filter

- **Remember last input**: on close, everything typed across the four tabs is saved to `gh-dl-settings.txt` next to the script (UTF-8, `key=value`, comments included) and restored on the next launch. Delete that file to reset to defaults; it is never shipped in the release zip, so forwarding the tool does not leak your paths.
- **Windows-only filter**: the Download Release page has a `Windows files only` checkbox (on by default). When checked the list keeps Windows builds (exe/msi/msix/appx) plus generic files (zip/json/sig/plugin bundles) and hides dmg/pkg/rpm/deb/AppImage/tar.gz; the log states how many were hidden. Uncheck to see everything again. `Download all matching` still matches against the full asset list.
- Verification suffixes (`.sig/.sha256/.asc`) are stripped before platform detection so `xxx.rpm.sig` is not misread as generic; `.app.tar.gz` counts as macOS.
- The selected item is scrolled into view after filtering.
- Internally the full `Assets` array is kept for matching while `ShownAssets` drives the list; every index-based lookup reads `ShownAssets`, so filtering can never pick the wrong file.
## Fixed in v2.4.5: cramped controls

- At 900px window height the Download Release page needed more room than the card had, so the action row (Probe / Download selected) was clipped by the card edge. The window is now 868 with a 150px list, and the whole button row is visible.
- Progress bar and status text are grouped and pinned to the bottom of the card.
- Also fixed the clone page, where a missing row definition stretched the buttons and overlapped the progress bar.

## Changed in v2.4.4: smaller list, taller log, open-folder button

- The asset list now has a fixed 170px height (about 5–6 rows) instead of filling the page.
- The log pane grows from 196 to 280, enough to follow a whole query → probe → download → verify run.
- New "Open folder" button next to the save directory on the Download Release tab: opens Explorer, creating the folder first if needed.

## Changed in v2.4.3: file list fills the space

- The asset list on the Download Release tab used to be a fixed 90px (four rows with a big empty area below). It now takes all remaining height, and the default window height goes from 744 to 836, so a typical screen shows 8–10 rows and the list grows when you resize.
- The progress bar and status text stay pinned to the bottom of the card.

## Fixed in v2.4.2: launch and version list

- **Double-click again no longer looks dead.** A second launch used to exit silently when it saw another instance running. It now restores and raises the existing window first, and only shows an 8-second auto-dismiss hint if no window can be found.
- **Fixed `Cannot find a positional parameter that accepts argument "$null"` when fetching release info.** Removing the old proxy tab also removed the `$script:ProxyParam` definition, while three `Invoke-RestMethod` calls still splatted `@pp`; splatting `$null` produced that error. The empty hashtable is restored, so version list / file view / download / clone work again.

## New in v2.4.1: modern UI refresh

The window was restyled; behaviour and the CLI are unchanged:

- Light blue-grey canvas with white rounded cards (14 px radius, soft shadow), accent #2C6BEC, two levels of grey text.
- Custom rounded templates for text boxes, combo boxes, check boxes, buttons, progress bars and tabs. Primary actions are solid accent with a soft glow, secondary ones are light with a hairline border.
- Loading feedback: on startup, when fetching the release or asset list, when picking a clone source and when auto-selecting a download mirror, a translucent overlay shows what is happening plus a small moving bar.
- Consistent ~34 px input rows, buttons aligned to the same height, progress and status pinned to the card bottom, window sized for 150% display scaling.

## New in v2.4.0: manage mirrors in the UI (replaces the v2.3.0 proxy tab)

The fourth tab "Mirrors" exposes the mirror list that used to be file-only:

- **Built-in** (from mirrors.txt): cannot be deleted, only enabled/disabled; changes apply immediately.
- **Custom**: type an address and click Add, stored in mirrors-user.txt; can be toggled and deleted.
- **Disabled state** is written to mirrors-off.txt and removed automatically when re-enabled.
- Speed tests, release downloads and clones only use enabled mirrors; if none is enabled the tool falls back to direct GitHub.
- The CLI reads the same three files, so behaviour matches.

## New in v2.2.1: release downloads pick the fastest mirror automatically

Clicking Download without a prior speed test now probes every mirror first (first 1 MB of the asset, 5 s cap each, in parallel), ranks them by real throughput and uses the fastest one; sources under 30 KB/s are dropped and a total failure falls back to direct GitHub.

A tiny, dependency-free Windows tool that **speed-tests several GitHub mirror proxies in parallel** and then downloads a release asset or clones a repo through the fastest one. Direct GitHub access in mainland China often crawls at a few KB/s; through a working proxy it reaches ~10 MB/s.

- **GUI** (`启动-图形界面.bat`, WPF, three tabs) — release download, single-file download, clone
- **CLI** (`启动-命令行.bat`) — scriptable / batch

No installation. Requires only the built-in PowerShell 5.1 (PowerShell 7 is optional) and `curl.exe`. Git is needed only for cloning.

## New in v2.2.0: measure before cloning, auto-switch on stall

- Before each clone the tool downloads `<mirror>/https://github.com/owner/repo/archive/HEAD.zip` from every mirror in parallel (5 s cap each) and ranks them by real throughput, not by `git ls-remote` handshake time. Sources below 50 KB/s are dropped.
- If a clone receives no data for 60 seconds, the git process is killed, the partial directory removed, and the next fastest source is retried automatically.

## What's new in v2.4.1

| Feature | GUI | CLI |
|---|---|---|
| Release picker — pulls the last 20 tags into an editable dropdown | ✔ | `-ListTags` |
| Batch download — queue every matching asset | ✔ multi-select / "download all matches" | `-All` |
| Resume — continue a half-downloaded file | ✔ automatic | `-Resume` |
| Single-file download from a repo (raw channel, no API) | ✔ "Repo file" tab | `-File` / `-Ref` |
| Sparse clone — fetch only a few subdirectories | ✔ | — |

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
