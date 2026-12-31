# npmassacre

Find and delete `node_modules` folders without Node.js. Inspired by [npkill](https://github.com/zaldih/npkill), written in [Blood](https://blood-lang.org/).

## Install

```sh
# Homebrew (macOS Apple silicon & Linux)
brew install lndgalante/tap/npmassacre

# npm / npx
npx npmassacre
npm install -g npmassacre
```

Prebuilt binaries (`macos-arm64`, `linux-arm64`, `linux-x86_64`) are also on [GitHub Releases](https://github.com/lndgalante/npmassacre/releases).

## macOS menu bar

[Download for Mac](https://npmassacre.com/npmassacre.dmg) (Apple silicon, macOS 15 or later) and drag the app to Applications. Apple certification is coming soon. Until then, macOS blocks the first launch. Do this once ([see pictures](https://npmassacre.com/#install)):

1. Open npmassacre. Click **Done**, not Move to Trash.
2. In **System Settings**, open **Privacy & Security** and scroll down.
3. Click **Open Anyway**, then **Open Anyway** again.

To build and launch it yourself, use the [source build tools](#build-from-source) and Swift 6.

```sh
make run-app
```

Click or right-click the [Node.js icon](https://nodejs.org/en/about/branding) beside the estimated cleanup size. The icon fills from the bottom as free space on your disk increases.

- **Clean All…** reviews projects with a regular `package.json`.
- **Projects** lists sizes, largest first. Choose a project to clean it alone. Folders without a manifest need individual review.
- **Auto-Clean…** schedules recurring cleanup and lets you choose projects to keep. It starts off.
- **Quit npmassacre** stops the app. It doesn't launch at login.

Manual cleanup shows the full paths before permanent deletion. Escape and Return both cancel the review. The app refreshes after cleanup, on wake, after dependency changes and periodically. Click the refresh arrow or press ⌘R in the menu to scan again.

The app scans writable project installations on the startup disk. It skips system and application files, hidden home folders, your Library, tool caches, symlinks, other volumes and folders it can't fully measure. macOS may request access to Desktop, Documents or Downloads. Hard-linked files count once when all their links are included. Shared APFS storage and snapshots can affect the space actually freed.

`make app` builds a self-contained `.build/npmassacre.app` with a local signature. Copy it to Applications to keep it. `make app-zip` packages the same bundle, and `make dmg` puts it in a disk image. To limit a scan to one tree, quit the app first and run `open .build/npmassacre.app --args --root "$HOME/Developer"`.

### Schedule cleanup

1. Open **Auto-Clean…** and switch on **Clean automatically**. Choose a first date and time. The default is weekly, or you can choose any interval from 1 to 365 days.
2. Under **Keep projects**, check the projects to skip. Use **Add Folder…** for a project that has no installation yet. The keep list matches exact project paths, so it survives reinstalls. Select each workspace you want to keep and update its path if you move it.
3. Click **Enable…** and confirm. Each run scans again and **permanently deletes eligible `node_modules` without another prompt**, including new projects. It skips kept projects and folders without a regular `package.json`. The keep list applies only to Auto-Clean.

The menu shows the next run. Open **Auto-Clean…** to see the last result, change settings or switch it off and save. **Stop This Cleanup** finishes the current folder and leaves the schedule intact. A missed cleanup runs once on wake or next launch. Each `--root` has separate settings.

## Usage

```sh
npmassacre ~/Developer          # interactive picker
npmassacre --list ~/Developer   # print sizes without deleting
npmassacre --list --no-size .   # paths only
npmassacre --json .             # JSON output
```

Defaults to the current directory (or pass `-d <path>`). Piping stdin/stdout or using `--list` / `--json` keeps it read-only.

| Key | Action |
| --- | --- |
| `↑` `↓` or `k` `j` | Move |
| `Space` | Mark or unmark |
| `a` | Mark all (with a sibling `package.json`) or clear marks |
| `Enter` | Review marked paths before deleting |
| `q` or `Esc` | Quit |

Deletion is permanent. Confirm with `y` + `Enter` after reviewing the full paths.

Rows marked `[?]` have no sibling `package.json` and must be marked one by one. Rows marked `[!]` contain another mount and can't be selected. Before deleting, `npmassacre` re-checks each folder's identity and never follows symlinks or crosses filesystems.

## How much did you save?

[Comment your number](https://github.com/lndgalante/npmassacre/issues/1), like `12.4 GB`. The issue's title keeps everyone's total.

## Benchmarks

Median of 15 warm runs (full command, Apple M3 Max, macOS 26.6.2) against [npkill](https://github.com/zaldih/npkill) 1.0.0 on Node 26.15.1:

| Scenario | npkill | npmassacre | Speedup |
| --- | ---: | ---: | ---: |
| Small project (600 files), sizes | 118.02 ms | 2.85 ms | 41.5× |
| Small project (600 files), paths only | 115.04 ms | 2.44 ms | 47.2× |
| One app (10k files), sizes | 165.96 ms | 9.17 ms | 18.1× |
| Monorepo (20 apps, 96k files), sizes | 374.91 ms | 75.97 ms | 4.9× |
| Monorepo (20 apps, 96k files), first result | 107.67 ms | 3.47 ms | 31.1× |
| Small project, remove | 162.94 ms | 19.05 ms | 8.6× |

Peak memory across all scans: **3.3 MiB** vs **479.0 MiB** for npkill. Binary size: ~770 KB.

To run the full benchmark suite ([bench.py](bench.py)):

```sh
make bench NPKILL=../npkill/lib/cli.js
```

## Build from source

Requires [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28), Clang 16+, Git, and Make (plus Python 3 for tests):

```sh
make
make test
make install PREFIX="$HOME/.local"
```

## License

[MIT](LICENSE)
