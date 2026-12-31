# npmassacre

Find `node_modules` directories, see which ones take up the most space, and remove selected installations. Inspired by [npkill](https://github.com/zaldih/npkill), written in [Blood](https://blood-lang.org/). The native executable runs without Node.js.

## Install

**Homebrew** (macOS Apple silicon and Linux):

```sh
brew install lndgalante/tap/npmassacre
```

**npm / npx** (downloads the native binary for your platform):

```sh
npx npmassacre
npm install -g npmassacre
```

Installing via Homebrew or a release binary avoids Node's wrapper startup overhead (~40 ms vs ~2.3 ms native).

**Prebuilt binaries**: download `macos-arm64`, `linux-arm64`, or `linux-x86_64` archives and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/lndgalante/npmassacre/releases).

## Usage

```sh
npmassacre ~/Developer                  # open the picker
npmassacre --list ~/Developer           # show sizes without the picker
npmassacre --list --no-size .           # find paths without entering node_modules
npmassacre --json .                     # machine-readable report
```

The root defaults to the current directory. You can also pass it with `-d`. Piping input or output, setting `TERM=dumb`, or using `--list` (`-l`, `--dry-run`) or `--json` makes the command read-only.

## Remove folders

The picker opens at once and lists folders while the scan runs. You can move, mark and review before it ends. A `+` after a size means that part of the folder is still unmeasured or unreadable.

| Key | Action |
| --- | --- |
| ↑ ↓ or k j | Move |
| Space | Mark or unmark the current folder |
| a | Mark all folders that have a `package.json` beside them, or clear all marks |
| Enter | Stop scanning and review the full paths you marked |
| q or Esc | Quit without deleting |

`[?]` means that there is no `package.json` beside the folder, so it could hold source code. Mark those one at a time. `[!]` means that the folder contains another volume and cannot be selected.

**Deletion is permanent.** Only `y` or `Y` followed by Enter at the review prompt starts removal. Enter alone cancels. Check the paths and stop any running installs first.

Before deleting, npmassacre checks the identity and change time of each selected folder again. A folder that was replaced, or whose direct contents changed, stays as it is. Changes deeper inside go unnoticed. It never follows symlinks or enters other volumes, and removes links inside an installation as links. An installation that is locked or write-protected as a whole keeps its contents. If only something inside cannot be removed, npmassacre removes the rest and names the first entry that is left. There is no undo.

## Build

Use [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28), Clang 16 or later, Git and Make. The first build fetches the official Blood packages pinned in `package.lock`.

```sh
make
./npmassacre --help
make test                         # also requires Python 3
make install PREFIX="$HOME/.local"
```

The build uses `.tools/blood/bin/blood` when present, then `blood` on PATH. Override it with `BLOOD=/path/to/blood make`. Tested on Apple silicon running macOS, and on Linux arm64 in a container.

## Scan behavior

- Each result is an outermost `node_modules` folder. Nested installations count toward its size.
- The scan skips symlinks, other volumes, macOS app bundles, and [common tool, cache and version control folders](scan.blood). In your home folder it also skips `Library` and everything that starts with a dot, because editors and package managers keep their own dependencies there. Pass one of those as the root to scan it anyway. The global packages of a Node.js installation never appear. Skipped volumes are named on stderr. `.gitignore` has no effect.
- Sizes estimate allocated file blocks plus 4 KiB per subfolder. Hard links, cloned files and shared package stores can reduce the space actually freed. Results are sorted by descending size, then project path.
- JSON contains `results` with absolute `path` and byte `size`, a byte `total`, and `scan_ns`. A size is `null` when it was skipped or is incomplete, and so is the total when any part of the scan failed. Project paths must be valid UTF-8. Names inside an installation can be anything.
- Exit codes are `0` for success or cancellation, `1` for scan or removal errors, and `2` for invalid arguments. Errors go to stderr. In the picker, unreadable folders count as an error only when nothing was found.

## Performance

Median wall time of 15 runs per command with a warm disk cache, on an Apple M3 Max with macOS 26.6.2 while other programs were open. Every figure is a whole command, from process start to exit. "First folder" ends when the terminal shows a result. "Remove" includes finding the folder and answering the prompt.

| Temporary tree | Task | npkill | npmassacre | Speedup |
| --- | --- | ---: | ---: | ---: |
| Small project, 600 files | Sizes | 118.02 ms | 2.85 ms | 41.5× |
| | Paths only | 115.04 ms | 2.44 ms | 47.2× |
| | First folder | 100.53 ms | 3.17 ms | 31.7× |
| | Remove | 162.94 ms | 19.05 ms | 8.6× |
| One app, 10,000 files | Sizes | 165.96 ms | 9.17 ms | 18.1× |
| | Paths only | 115.64 ms | 2.50 ms | 46.2× |
| | Remove | 882.99 ms | 272.02 ms | 3.2× |
| pnpm store, 10,000 files | Sizes | 175.23 ms | 19.72 ms | 8.9× |
| Dependencies nested 12 deep, 7,200 files | Sizes | 147.25 ms | 20.71 ms | 7.1× |
| 24 apps, 24,000 files, 2,000 source folders | Sizes | 208.65 ms | 34.20 ms | 6.1× |
| | Paths only | 135.29 ms | 21.83 ms | 6.2× |
| Monorepo, 20 apps, 96,000 files | Sizes | 374.91 ms | 75.97 ms | 4.9× |
| | Paths only | 112.90 ms | 2.56 ms | 44.1× |
| | First folder | 107.67 ms | 3.47 ms | 31.1× |
| Source tree, 18,000 folders in one project | Sizes | 423.18 ms | 193.13 ms | 2.2× |
| | Paths only | 421.07 ms | 189.80 ms | 2.2× |

Peak memory over all scans was 3.3 MiB, against 479.0 MiB for npkill. The executable is 770 KB on Apple silicon.

The target was 1,000×, and no whole command can reach it. Starting and ending an empty program (`true`) took 1.60 ms here, and a scan 1,000 times faster than npkill would have to finish within 0.1 to 0.4 ms. On small trees, most of the time is process startup. On large ones it is the kernel opening and reading folders, which more than five threads only slow down. npmassacre keeps no index between runs, because a stale one could show wrong sizes.

Without a warm cache the disk decides. On a freshly mounted disk image, sizes took 1.51 s against 2.98 s for a similar monorepo, and 1.02 s against 1.97 s for a similar source tree (medians of 5 runs). The benchmark script does not cover these runs, and a disk image can behave differently from an internal SSD.

The baseline was npkill 1.0.0 at `ca90848` on Node 26.15.1, limited to `node_modules` with age checks disabled. [The benchmark](bench.py) rotates the command order, discards one warm-up per command and stops if the tools report different paths or sizes. It creates and deletes its own temporary trees.

To reproduce, build the matching npkill checkout with `npm ci --ignore-scripts` and `npm run build` in that checkout. Then run this from the npmassacre directory.

```sh
make bench NPKILL=../npkill/lib/cli.js
```

## License

[MIT](LICENSE)
