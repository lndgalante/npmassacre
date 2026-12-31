# npmassacre

Find `node_modules` directories, see which ones take up the most space, and remove selected installations. Inspired by [npkill](https://github.com/zaldih/npkill), written in [Blood](https://blood-lang.org/). The native executable runs without Node.js.

```sh
./npmassacre ~/Developer                  # open the picker
./npmassacre --list ~/Developer           # show sizes without the picker
./npmassacre --list --no-size .           # find paths without entering node_modules
./npmassacre --json .                     # machine-readable report
```

The root defaults to the current directory. You can also pass it with `-d`. Piping input or output, setting `TERM=dumb`, or using `--list` (`-l`, `--dry-run`) or `--json` makes the command read-only.

## Remove folders

| Key | Action |
| --- | --- |
| ↑ ↓ or k j | Move |
| Space | Mark or unmark the current folder |
| a | Mark all eligible folders or clear all marks |
| Enter | Review the full paths you marked |
| q or Esc | Quit without deleting |

**Deletion is permanent.** Only `y` or `Y` followed by Enter at the review prompt starts removal. Enter alone cancels. Check the paths and stop any running installs first.

The picker checks each selected directory's identity and change time again before deletion. It opens each path component relative to its parent, refuses to descend across devices during deletion, and removes symlinks inside an installation as links. A failed removal can leave a partially cleared folder. There is no undo.

## Build

Use [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28), Clang 16 or later, Git and Make. The first build fetches the official Blood packages pinned in `package.lock`.

```sh
make
./npmassacre --help
make test                         # also requires Python 3
make install PREFIX="$HOME/.local"
```

The build uses `.tools/blood/bin/blood` when present, then `blood` on PATH. Override it with `BLOOD=/path/to/blood make`. Tested on Apple silicon running macOS.

## Scan behavior

- Each result represents an outermost `node_modules` directory. Nested installations count toward its size. Discovery skips symlinks, macOS app bundles, and [common tool, cache and version control directories](scan.blood). It does not apply `.gitignore`.
- Discovery uses UTF-8 directory names and limits recursion to 256 levels. Size calculation and removal support raw filenames inside an installation.
- Sizes estimate allocated file blocks plus 4 KiB per subdirectory. Hard links, cloned files and shared package stores can reduce the space actually freed. Results are sorted by descending size, then project path.
- JSON contains `results` with absolute `path` and byte `size`, a byte `total`, and `scan_ns`. Skipped or unavailable sizes are `null`, as is the total when any part of a scan fails. A row marked `[!]` in the picker cannot be selected.
- Exit codes are `0` for success or cancellation, `1` for scan or removal errors, and `2` for invalid arguments. Errors go to stderr.

## Performance

Median wall time for 15 warm runs per command on an Apple M3 Max with macOS 26.6.2. These figures include process startup, scanning, JSON output and exit. These runs fell short of the 1,000× target.

| Temporary tree | Mode | npkill | npmassacre | Speedup |
| --- | --- | ---: | ---: | ---: |
| 1 app, 10,000 dependency files | Sizes | 176.59 ms | 10.32 ms | 17.1× |
| 1 app, 10,000 dependency files | Paths only | 121.67 ms | 3.71 ms | 32.8× |
| pnpm layout, 10,000 dependency files | Sizes | 186.32 ms | 18.89 ms | 9.9× |
| pnpm layout, 10,000 dependency files | Paths only | 122.45 ms | 3.67 ms | 33.4× |
| 24 apps, 24,000 dependency files and 2,000 source directories | Sizes | 209.92 ms | 35.65 ms | 5.9× |
| Same workspace | Paths only | 140.24 ms | 23.24 ms | 6.0× |

The baseline was npkill 1.0.0 at `ca90848` on Node 26.15.1, limited to `node_modules` with age checks disabled. [The benchmark](bench.py) alternates command order, discards one warm-up per command and checks paths and sizes on every run. It also prints each tool's internal scan timer. Those timers cover different work and have different precision.

To reproduce, build the matching npkill checkout with `npm ci --ignore-scripts` and `npm run build` in that checkout. Then run this from the npmassacre directory.

```sh
make bench NPKILL=../npkill/lib/cli.js
```

## License

[MIT](LICENSE)
