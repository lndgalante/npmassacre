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
